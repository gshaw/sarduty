// A file drop (<.file_drop>, or <.list_drop> with data-many): LiveView takes a dropped
// file itself, through phx-drop-target. This adds paste, for a screenshot or a file
// copied in Finder: a file pasted anywhere on the page goes to the drop's upload, as a
// dropped one would, every file for a list and the first for a box. Only on a page with
// one drop, so a paste never guesses which upload it is for.
//
// A list takes no drop on a phone, an iPad, or a narrow window, where it is Add files
// alone (/styles/file-drop#list): the rule that hides its .drop-words in file_drop.css.
// Stopping the drag here keeps it from LiveView's own listeners, on the window.
export const FileDrop = {
  mounted() {
    this.onPaste = event => {
      const files = [...(event.clipboardData?.files || [])]
      if (files.length === 0) return
      if (document.querySelectorAll("[phx-hook=FileDrop]").length > 1) return
      event.preventDefault()
      this.upload(this.el.dataset.upload, "many" in this.el.dataset ? files : files.slice(0, 1))
    }
    window.addEventListener("paste", this.onPaste)

    if ("many" in this.el.dataset) {
      const noDrop = window.matchMedia("(pointer: coarse), (width < 40rem)")
      const refuse = event => {
        if (!noDrop.matches) return
        event.preventDefault()
        event.stopPropagation()
      }
      this.el.addEventListener("dragenter", refuse)
      this.el.addEventListener("drop", refuse)
    }
  },

  destroyed() {
    window.removeEventListener("paste", this.onPaste)
  },
}
