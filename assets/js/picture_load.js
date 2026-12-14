// A LiveView patch puts is-loading back, so updated() takes it off again for an image
// already loaded.
export const PictureLoad = {
  mounted() { this.watch() },
  updated() { this.watch() },
  watch() {
    const img = this.el.querySelector("img")
    const done = () => this.el.classList.remove("is-loading")
    if (!img || img.complete) return done()
    img.addEventListener("load", done, {once: true})
    img.addEventListener("error", done, {once: true})
  },
}
