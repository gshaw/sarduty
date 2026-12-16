// Reads a member card's QR code with the phone's camera on /verify and sends the text
// to the LiveView, which takes the code out of it. It never follows a link from a card.
// With data-reader="barcode", as on the equipment pages, it reads an item's barcode
// instead: Code 128, Code 39, UPC and EAN, and QR codes.
// With data-continuous, as on Take attendance, it keeps scanning after a read
// and skips the same card for a few seconds, so one card held up isn't recorded twice.
// With data-each-once too, as on a batch's Scan more (#1224), every code is skipped until
// it has been out of view that long, not only the last one read: an item's label and its
// serial number are often in view together. It sends every new one in view at once, as
// {codes}, and the page says which is which.
// Once an item saves (the good tone), it sends nothing until that item's codes have left
// the view: the maker's part number beside them, read late, isn't the next one's label.
// With data-override-input, each read also sends that input's value, so the time box on
// Take attendance counts even if the phone never sent a change for it.
// With data-autostart, the camera opens as the page loads, as /verify does after
// Verify another card when the last card was scanned. The page already has the camera's
// permission then, so no tap is needed.
// The scanning flag goes on the [data-scan-state] element inside the hook. LiveView
// patches the data attributes of a phx-update="ignore" container, so a flag on the
// container itself is wiped by the next render while the camera keeps running.
// The camera stops when the page goes to the background. Back on the page, the tap on
// Scan restarts it, and an iPhone needs that tap before a scan can make a sound.
// Switch camera, shown when the device has more than one, swaps the back and front
// cameras. The front camera serves an iPad kiosk facing the members (#248). The choice
// is remembered on the device, and the front camera's picture is mirrored like a mirror.
// A QR reader reads only around the aim square drawn on the picture, which is faster on
// an iPad than reading every whole frame (#752). The screen stays on while it scans, so
// an iPad at the door doesn't sleep and stop the camera.
const PAUSE_MS = 1500
const SAME_CARD_MS = 5000
// A code in view isn't read in every frame, so it has left only after this long unread.
const LEFT_VIEW_MS = 1000
// The aim square's share of the picture's short side, as .scanner-aim in scanner.css,
// and how much more than it is read, so a card held a little off still reads. The read
// area is centred, and covers the square set a little above the centre.
const AIM = 0.56
const AIM_MARGIN = 1.3
// How many codes in view a reader with data-each-once reads: a label, a serial number, and
// a few more the maker printed beside it.
const EACH_ONCE_CODES = 6

// Each reader is its own chunk, so a page downloads only the one it uses. A reader takes
// the camera's picture and how many codes to look for, and answers the texts it found.
const READERS = {
  qr: () =>
    import("../vendor/jsqr").then(({default: jsQR}) => ({data, width, height}) => [jsQR(data, width, height)?.data].filter(Boolean)),
  barcode: () => import("./barcode_reader").then(module => module.read),
}

// Both readers take the camera's default picture. Asking an iPhone for 1280×720 started
// the camera but left the picture blank (2026-10-11).
const FACING_KEY = "sarduty:scan-facing"
const FACING = ["environment", "user"]

function savedFacing() {
  const facing = localStorage.getItem(FACING_KEY)
  return FACING.includes(facing) ? facing : "environment"
}

export const QRScanner = {
  mounted() {
    // Start loading the reader now so a tap on Scan doesn't wait for it.
    this.reader = this.el.dataset.reader in READERS ? this.el.dataset.reader : "qr"
    this.decoder = READERS[this.reader]()
    this.video = this.el.querySelector("video")
    this.aim = this.el.querySelector("[data-scan-aim]")
    this.canvas = document.createElement("canvas")
    this.state = this.el.querySelector("[data-scan-state]")
    this.seen = new Map()
    this.el.querySelector("[data-scan-start]").addEventListener("click", () => this.start())
    this.el.querySelector("[data-scan-stop]").addEventListener("click", () => this.stop())
    this.flip = this.el.querySelector("[data-scan-flip]")
    this.flip.querySelector("button").addEventListener("click", () => this.switchCamera())
    this.onVisibility = () => document.hidden && this.stop()
    document.addEventListener("visibilitychange", this.onVisibility)
    this.sent = []
    this.saved = {codes: [], at: 0}
    this.handleEvent("scan-sound", ({sound}) => {
      if (sound !== "ok") return
      this.saved = {codes: this.sent, at: Date.now()}
      this.sent = []
    })
    if ("autostart" in this.el.dataset) this.start()
  },

  destroyed() {
    document.removeEventListener("visibilitychange", this.onVisibility)
    this.stop()
  },

  // A second tap while the reader loads would open the camera twice, and an iPhone
  // blanks the first camera when a second one opens.
  async start() {
    if (this.starting || this.stream) return
    this.starting = true
    try {
      this.decode = await this.decoder
      this.facing = savedFacing()
      this.stream = await navigator.mediaDevices.getUserMedia({video: {facingMode: this.facing}})
    } catch (_error) {
      this.pushEvent("scan_failed", {})
      return
    } finally {
      this.starting = false
    }
    this.freshVideo()
    this.video.srcObject = this.stream
    this.video.style.transform = this.facing === "user" ? "scaleX(-1)" : ""
    try {
      await this.video.play()
    } catch (_error) {
      this.stop()
      this.pushEvent("scan_failed", {})
      return
    }
    this.state.dataset.scanning = "true"
    this.showFlip()
    this.keepAwake()
    this.tick()
  },

  // Each start plays into a new video made here. Come from another page and LiveView
  // builds the page's video in a <template>, and an iPhone then plays the camera into it
  // without drawing the picture. And a video that played one camera keeps its size when
  // Switch camera gives it the other, so the picture no longer fills the width
  // (2026-10-26).
  freshVideo() {
    const video = document.createElement("video")
    video.className = this.video.className
    video.muted = true
    video.playsInline = true
    this.video.replaceWith(video)
    this.video = video
  },

  // Cameras are listed only once the page may use one, so this runs after the first.
  async showFlip() {
    const devices = await navigator.mediaDevices.enumerateDevices().catch(() => [])
    this.flip.hidden = devices.filter(device => device.kind === "videoinput").length < 2
  },

  // The old camera stops first, since an iPhone blanks a camera when a second one opens.
  switchCamera() {
    localStorage.setItem(FACING_KEY, this.facing === "user" ? "environment" : "user")
    this.stop()
    this.start()
  },

  stop() {
    cancelAnimationFrame(this.frame)
    clearTimeout(this.frame)
    this.stream?.getTracks().forEach(track => track.stop())
    this.stream = null
    delete this.state.dataset.scanning
    this.wakeLock?.then(lock => lock?.release()).catch(() => {})
    this.wakeLock = null
  },

  // Safari 16.4 and up. A browser without it, or one that refuses, just sleeps as before.
  keepAwake() {
    this.wakeLock = navigator.wakeLock?.request("screen").catch(() => null)
  },

  // The part of the camera's frame to read: around the aim square, or all of it. The
  // picture covers its box, so the square's size in the frame is its size on screen
  // divided by the cover's scale.
  readArea(width, height) {
    if (!this.aim) return {x: 0, y: 0, width, height}
    const {clientWidth: boxWidth, clientHeight: boxHeight} = this.video
    const scale = Math.max(boxWidth / width, boxHeight / height) || 1
    const onScreen = Math.min(boxWidth, boxHeight) * AIM * AIM_MARGIN
    const size = Math.round(Math.min(onScreen / scale, width, height))
    return {x: Math.round((width - size) / 2), y: Math.round((height - size) / 2), width: size, height: size}
  },

  pushScanned(codes) {
    if ("eachOnce" in this.el.dataset) {
      this.sent.push(...codes)
      this.pushEvent("scanned", {codes})
      return
    }
    const [code] = codes
    const input = document.getElementById(this.el.dataset.overrideInput || "")
    this.pushEvent("scanned", input ? {code, override: input.value} : {code})
  },

  savedInView(codes, now) {
    const still = codes.filter(code => this.saved.codes.includes(code))
    still.forEach(code => this.seen.set(code, now))
    if (still.length > 0) this.saved.at = now
    return now - this.saved.at < LEFT_VIEW_MS
  },

  // The barcode reader answers later, so a tick checks the camera is still the one it
  // started with. Otherwise a Stop and Scan during a read would run two loops.
  async tick() {
    const stream = this.stream
    if (!stream) return
    const {videoWidth, videoHeight} = this.video
    if (videoWidth > 0) {
      const {x, y, width, height} = this.readArea(videoWidth, videoHeight)
      this.canvas.width = width
      this.canvas.height = height
      const context = this.canvas.getContext("2d", {willReadFrequently: true})
      context.drawImage(this.video, x, y, width, height, 0, 0, width, height)
      const eachOnce = "eachOnce" in this.el.dataset
      let codes
      try {
        codes = await this.decode(context.getImageData(0, 0, width, height), eachOnce ? EACH_ONCE_CODES : 1)
      } catch (_error) {
        // The barcode reader's .wasm file did not load.
        this.stop()
        this.pushEvent("scan_failed", {})
        return
      }
      if (this.stream !== stream) return
      if (codes.length > 0) {
        if (!("continuous" in this.el.dataset)) {
          this.stop()
          this.pushScanned(codes)
          return
        }
        const now = Date.now()
        if (eachOnce && this.savedInView(codes, now)) {
          this.frame = requestAnimationFrame(() => this.tick())
          return
        }
        const fresh = codes.filter(code => now - (this.seen.get(code) ?? -Infinity) > SAME_CARD_MS)
        if (fresh.length > 0 && !eachOnce) this.seen.clear()
        codes.forEach(code => this.seen.set(code, now))
        if (fresh.length > 0) {
          this.pushScanned(fresh)
          this.frame = setTimeout(() => this.tick(), PAUSE_MS)
          return
        }
      }
    }
    this.frame = requestAnimationFrame(() => this.tick())
  },
}
