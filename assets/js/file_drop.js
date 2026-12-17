// A file drop (<.file_drop>, or <.list_drop> with data-many). LiveView takes a file
// dropped on the box itself, through phx-drop-target. This adds paste to both, for a
// screenshot or a file copied in Finder: a file pasted anywhere on the page goes to the
// drop's upload, as a dropped one would, every file for a list and the first for a box.
//
// A list takes a drop anywhere on the page, where LiveView's drop target only reaches an
// element inside its view, so this listens on the window and uploads them as a paste
// does. While files are over the page, the root element has .is-dropping, outside what
// LiveView patches. A list takes no drop on a phone, an iPad, or a narrow window, where it
// is Add files alone (/styles/file-drop#list): the rule that hides its .drop-words in
// file_drop.css.
//
// Both only on a page with one drop, so neither ever guesses which upload it is for.
export const FileDrop = {
  mounted() {
    this.leaving = new AbortController()
    const listen = (event, handler) =>
      window.addEventListener(event, handler, {signal: this.leaving.signal})
    const many = "many" in this.el.dataset

    listen("paste", event => {
      const files = [...(event.clipboardData?.files || [])]
      if (files.length === 0 || !onlyDrop()) return
      event.preventDefault()
      this.upload(this.el.dataset.upload, many ? files : files.slice(0, 1))
    })

    if (!many) return

    const noDrop = window.matchMedia("(pointer: coarse), (width < 40rem)")
    // Chrome says a picture dragged off this page is a file too, which would add a copy.
    let ours = false
    let left
    const takes = event =>
      !ours && !noDrop.matches && onlyDrop() && event.dataTransfer?.types.includes("Files")

    listen("dragstart", () => ours = true)
    listen("dragend", () => ours = false)
    listen("dragover", event => {
      clearTimeout(left)
      if (takes(event)) dropping(true)
    })
    // Nothing the drag went to next: it left the window, or was let go with Escape. A
    // Safari from before March 2026 says so at every element it crosses (WebKit bug
    // 66547), so the edge waits for the next dragover, or it would flicker.
    listen("dragleave", event => {
      if (!event.relatedTarget) left = setTimeout(() => dropping(false), 100)
    })
    listen("drop", event => {
      clearTimeout(left)
      dropping(false)
      if (!takes(event)) return
      event.preventDefault()
      const files = [...event.dataTransfer.files]
      if (files.length > 0) this.upload(this.el.dataset.upload, files)
    })
  },

  destroyed() {
    this.leaving.abort()
    dropping(false)
  },
}

const onlyDrop = () => document.querySelectorAll("[phx-hook=FileDrop]").length === 1
const dropping = on => document.documentElement.classList.toggle("is-dropping", on)
