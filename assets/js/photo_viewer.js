// An activity's photo over its Overview (#1032): <dialog phx-hook="PhotoViewer">. It
// opens once it's on the page, and goes when the page drops it. Escape and a click
// outside follow its Close link, and the arrow keys and a swipe its Previous and Next,
// so the address always says which photo shows.
const SWIPE = 48

export const PhotoViewer = {
  mounted() {
    const follow = name => this.el.querySelector(`a[data-viewer=${name}]`)?.click()

    this.el.addEventListener("cancel", event => {
      event.preventDefault()
      follow("close")
    })
    this.el.addEventListener("click", event => {
      if (event.target === this.el) follow("close")
    })
    this.el.addEventListener("keydown", event => {
      if (event.key === "ArrowLeft") follow("previous")
      if (event.key === "ArrowRight") follow("next")
    })

    let startX = null
    this.el.addEventListener("touchstart", event => {
      startX = event.touches.length === 1 ? event.touches[0].clientX : null
    }, {passive: true})
    this.el.addEventListener("touchend", event => {
      if (startX === null) return
      const moved = event.changedTouches[0].clientX - startX
      startX = null
      if (Math.abs(moved) > SWIPE) follow(moved < 0 ? "next" : "previous")
    })

    this.el.showModal()
  },
}
