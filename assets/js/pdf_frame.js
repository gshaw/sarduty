// A PDF's frame on its page (<.file_page>): the browser's own viewer draws it, and the
// PDF's faded first page covers it until the viewer has the file. Chrome's frame fires
// load the moment its viewer starts, then sits dark and empty while its own download
// comes. So the page reads the file and gives the frame what it read: the frame starts
// with the whole file, and the file comes once. The cover fades over the viewer's first
// draw, which took 200 ms after load in Chrome 158. It starts once it shows, so a phone,
// which hides it, never fetches the PDF.
export const PdfFrame = {
  mounted() {
    this.observer = new IntersectionObserver((entries) => {
      if (!entries.some((entry) => entry.isIntersecting)) return
      this.observer.disconnect()
      this.show()
    })
    this.observer.observe(this.el)
  },

  // The file was renamed while the page was open.
  updated() {
    const frame = this.el.querySelector("iframe")
    if (frame) frame.title = this.el.dataset.title
  },

  destroyed() {
    this.observer.disconnect()
    this.reading?.abort()
    if (this.url) URL.revokeObjectURL(this.url)
  },

  async show() {
    this.reading = new AbortController()
    const cover = this.el.querySelector(".file-frame-loading")
    // A read that fails leaves the faded page, with Download under it: the browser's own
    // load of the address would draw the dark viewer it's there to hide.
    this.url = await fetch(this.el.dataset.src, {signal: this.reading.signal})
      .then((response) => (response.ok ? response.blob() : Promise.reject()))
      .then((blob) => URL.createObjectURL(blob))
      .catch(() => null)
    if (this.reading.signal.aborted) return
    if (!this.url) return cover?.classList.add("is-failed")

    const frame = document.createElement("iframe")
    frame.id = "file-frame"
    frame.title = this.el.dataset.title
    frame.addEventListener(
      "load",
      () => cover?.classList.add("is-gone"),
      {once: true}
    )
    frame.src = this.url
    this.el.prepend(frame)
  },
}
