// A phone opens its camera app for capture="user" on the file input; a computer ignores
// it and opens the file picker, so a computer's camera opens in the page instead.
// Add files (#1184) asks for the camera its button names (data-photo-capture).
// LiveView takes a dropped photo itself (phx-drop-target); this adds paste.
const onComputer = () => !matchMedia("(pointer: coarse)").matches

export const PhotoPick = {
  mounted() {
    this.camera = this.el.querySelector("[data-camera]")

    this.el.addEventListener("click", event => {
      const action = event.target.closest("[data-camera-action]")?.dataset.cameraAction
      if (action === "shoot") return this.shoot()
      if (action === "cancel") return this.cancelCamera()

      const button = event.target.closest("[data-photo-pick]")
      const input = this.input()
      if (!button || !input) return
      const camera = button.dataset.photoPick === "camera"
      if (camera && this.camera && onComputer()) {
        this.opener = button
        return navigator.mediaDevices?.getUserMedia ? this.openCamera() : this.cameraFailed()
      }
      // A phone offers its camera only to an input that takes images, and Add files'
      // takes any file so it can name the ones it refuses.
      this.anyFile ??= !input.hasAttribute("accept")
      if (camera) input.setAttribute("capture", button.dataset.photoCapture || "user")
      else input.removeAttribute("capture")
      if (this.anyFile && camera) input.setAttribute("accept", "image/*")
      else if (this.anyFile) input.removeAttribute("accept")
      input.click()
    })

    this.onKey = event => event.key === "Escape" && this.stream && this.cancelCamera()
    window.addEventListener("keydown", this.onKey)

    this.onPaste = event => {
      const files = [...(event.clipboardData?.files || [])]
      if (files.length === 0) return
      event.preventDefault()
      this.closeCamera()
      this.upload("file", files.slice(0, 1))
    }
    window.addEventListener("paste", this.onPaste)
  },

  destroyed() {
    window.removeEventListener("paste", this.onPaste)
    window.removeEventListener("keydown", this.onKey)
    this.closeCamera()
  },

  input() {
    return this.el.querySelector("input[type=file]")
  },

  // A webcam gives 640×480 unless asked for more; ideal takes what it has. The
  // permission can answer after Cancel or after the page has gone, and then nothing opens.
  async openCamera() {
    if (this.request || this.stream) return
    const request = (this.request = {})
    try {
      const stream = await navigator.mediaDevices.getUserMedia({
        video: {facingMode: "user", width: {ideal: 1920}, height: {ideal: 1080}},
      })
      if (this.request !== request) return stream.getTracks().forEach(track => track.stop())
      this.stream = stream
      const video = document.createElement("video")
      video.className = "photo-camera-video"
      video.muted = true
      video.playsInline = true
      video.srcObject = stream
      this.camera.querySelector("video").replaceWith(video)
      this.video = video
      await video.play()
    } catch (_error) {
      if (this.request !== request) return
      this.closeCamera()
      this.cameraFailed()
      return
    }
    if (this.request !== request) return
    this.request = null
    this.camera.hidden = false
    this.camera.querySelector("[data-camera-action=shoot]").focus()
  },

  // A browser opens a file picker only soon after a click, and a refused permission
  // can come later than that: then Select a photo waits for the next click.
  cameraFailed() {
    this.pushEvent("camera-failed", {})
    const input = this.input()
    if (!input) return
    if (navigator.userActivation?.isActive === false) {
      this.el.querySelector("[data-photo-pick=file]")?.focus()
      return
    }
    input.removeAttribute("capture")
    input.click()
  },

  shoot() {
    const video = this.video
    if (!video?.videoWidth) return
    const canvas = document.createElement("canvas")
    canvas.width = video.videoWidth
    canvas.height = video.videoHeight
    canvas.getContext("2d").drawImage(video, 0, 0)
    this.closeCamera()
    canvas.toBlob(blob => {
      if (blob) this.upload("file", [new File([blob], "camera.jpg", {type: "image/jpeg"})])
    }, "image/jpeg", 0.92)
  },

  cancelCamera() {
    this.closeCamera()
    if (this.opener?.isConnected) this.opener.focus()
  },

  closeCamera() {
    this.request = null
    this.stream?.getTracks().forEach(track => track.stop())
    this.stream = null
    if (this.video) this.video.srcObject = null
    if (this.camera) this.camera.hidden = true
  },
}

// What the server gets, in the form's hidden fields: `turns`, quarter turns clockwise,
// and the square in the turned photo: `x` and `y`, its centre as shares of the width and
// height, and `side`, as a share of the shorter side (Service.MemberPhoto.crop/3).
export const PhotoPlace = {
  mounted() {
    this.frame = this.el.querySelector("[data-photo-frame]")
    this.img = this.frame.querySelector("img")
    this.minSide = parseFloat(this.el.dataset.minSide) || 0.2
    this.slider = this.el.querySelector("[data-photo-tool=zoom]")
    this.preview = this.el.dataset.preview && document.getElementById(this.el.dataset.preview)
    this.state = this.startState()
    this.pointers = new Map()

    // The slider is not one of the form's fields: its moves never reach the server.
    this.slider?.addEventListener("input", event => {
      event.stopPropagation()
      this.state.side = this.sideFor(this.slider.valueAsNumber)
      this.draw({fromSlider: true})
    })
    this.slider?.addEventListener("change", event => event.stopPropagation())

    if (this.img.complete && this.img.naturalWidth) this.draw()
    else this.img.addEventListener("load", () => this.draw(), {once: true})

    this.resize = new ResizeObserver(() => this.draw())
    this.resize.observe(this.frame)

    this.frame.addEventListener("pointerdown", event => this.pointerDown(event))
    this.frame.addEventListener("pointermove", event => this.pointerMove(event))
    for (const name of ["pointerup", "pointercancel", "lostpointercapture"]) {
      this.frame.addEventListener(name, event => this.pointers.delete(event.pointerId))
    }
    this.frame.addEventListener("wheel", event => {
      event.preventDefault()
      this.zoom(Math.exp(event.deltaY * 0.002))
    }, {passive: false})
    this.frame.addEventListener("keydown", event => this.keyDown(event))

    this.el.addEventListener("click", event => {
      const tool = event.target.closest("[data-photo-tool]")?.dataset.photoTool
      if (tool === "rotate-left") this.rotate(-1)
      if (tool === "rotate-right") this.rotate(1)
    })
  },

  destroyed() {
    this.resize?.disconnect()
  },

  startState() {
    const start = {turns: 0, x: 0.5, y: 0.5, side: 1}
    for (const name of Object.keys(start)) {
      const value = parseFloat(this.el.querySelector(`input[name="photo[${name}]"]`)?.value)
      if (Number.isFinite(value)) start[name] = value
    }
    start.turns = ((Math.round(start.turns) % 4) + 4) % 4
    return start
  },

  turned() {
    const {naturalWidth: width, naturalHeight: height} = this.img
    return this.state.turns % 2 === 1 ? {width: height, height: width} : {width, height}
  },

  clamp() {
    const state = this.state
    const {width, height} = this.turned()
    const shorter = Math.min(width, height)
    state.side = Math.min(1, Math.max(this.minSide, state.side))
    const halfX = (state.side * shorter) / 2 / width
    const halfY = (state.side * shorter) / 2 / height
    state.x = Math.min(1 - halfX, Math.max(halfX, state.x))
    state.y = Math.min(1 - halfY, Math.max(halfY, state.y))
  },

  draw({fromSlider = false} = {}) {
    if (!this.img.naturalWidth) return
    this.clamp()
    const {turns, x, y, side} = this.state
    const {naturalWidth: w, naturalHeight: h} = this.img
    const {width, height} = this.turned()
    const sidePx = side * Math.min(width, height)
    const left = x * width - sidePx / 2
    const top = y * height - sidePx / 2
    // Each quarter turn clockwise, moved back so the turned photo starts at 0, 0.
    const turn = [
      "",
      `translate(${h}px, 0) rotate(90deg)`,
      `translate(${w}px, ${h}px) rotate(180deg)`,
      `translate(0, ${w}px) rotate(270deg)`,
    ][turns]

    for (const [box, img] of [[this.frame, this.img], [this.preview, this.preview?.querySelector("img")]]) {
      if (!box || !img) continue
      const scale = box.clientWidth / sidePx
      img.style.width = `${w}px`
      img.style.height = `${h}px`
      img.style.transform = `translate(${-left * scale}px, ${-top * scale}px) scale(${scale}) ${turn}`
    }

    if (this.slider && !fromSlider) this.slider.value = this.valueFor(side)

    for (const [name, value] of Object.entries(this.state)) {
      this.el.querySelector(`input[name="photo[${name}]"]`).value = value
    }
  },

  // The slider runs from 0, the whole photo, to 100, the closest zoom, evenly in steps
  // that each zoom by the same factor.
  sideFor(value) {
    return Math.pow(this.minSide, value / 100)
  },

  valueFor(side) {
    return (100 * Math.log(side)) / Math.log(this.minSide)
  },

  move(dx, dy) {
    const {width, height} = this.turned()
    const scale = this.frame.clientWidth / (this.state.side * Math.min(width, height))
    this.state.x -= dx / scale / width
    this.state.y -= dy / scale / height
    this.draw()
  },

  zoom(factor) {
    this.state.side *= factor
    this.draw()
  },

  // A quarter turn about the square's centre: 1 clockwise, -1 the other way.
  rotate(way) {
    const {x, y} = this.state
    this.state.turns = (this.state.turns + way + 4) % 4
    this.state.x = way === 1 ? 1 - y : y
    this.state.y = way === 1 ? x : 1 - x
    this.draw()
  },

  pointerDown(event) {
    this.frame.setPointerCapture(event.pointerId)
    this.pointers.set(event.pointerId, {x: event.clientX, y: event.clientY})
  },

  pointerMove(event) {
    const last = this.pointers.get(event.pointerId)
    if (!last) return
    const now = {x: event.clientX, y: event.clientY}

    if (this.pointers.size === 1) {
      this.move(now.x - last.x, now.y - last.y)
    } else if (this.pointers.size === 2) {
      const other = [...this.pointers.entries()].find(([id]) => id !== event.pointerId)[1]
      const before = Math.hypot(last.x - other.x, last.y - other.y)
      const after = Math.hypot(now.x - other.x, now.y - other.y)
      if (before > 0 && after > 0) this.zoom(before / after)
    }
    this.pointers.set(event.pointerId, now)
  },

  keyDown(event) {
    const step = (event.shiftKey ? 0.1 : 0.02) * this.frame.clientWidth
    const moves = {ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, -step], ArrowDown: [0, step]}
    if (moves[event.key]) this.move(...moves[event.key])
    else if (event.key === "+" || event.key === "=") this.zoom(0.8)
    else if (event.key === "-") this.zoom(1.25)
    else return
    event.preventDefault()
  },
}
