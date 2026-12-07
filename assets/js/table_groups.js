// The collapsed groups live here, not in the DOM: a LiveView patch re-renders the rows'
// classes and the buttons' aria-expanded, and the observer puts them back before the next
// paint. A group that loses its button, as when a search leaves one group, opens again.
export const TableGroups = {
  mounted() {
    this.collapsed = new Set()
    this.onClick = event => {
      const toggle = event.target.closest(".table-group-toggle")
      if (!toggle) return
      const id = toggle.getAttribute("aria-controls")
      if (!this.collapsed.delete(id)) this.collapsed.add(id)
      this.render()
    }
    this.onAll = () => {
      const ids = this.groupIds()
      if (ids.every(id => this.collapsed.has(id))) this.collapsed.clear()
      else for (const id of ids) this.collapsed.add(id)
      this.render()
    }
    this.el.addEventListener("click", this.onClick)
    this.el.addEventListener("table-groups:all", this.onAll)
    this.observer = new MutationObserver(() => this.render())
    this.observer.observe(this.el, {
      subtree: true,
      childList: true,
      attributes: true,
      attributeFilter: ["class", "aria-expanded"],
    })
    this.render()
  },
  updated() {
    this.render()
  },
  destroyed() {
    this.observer.disconnect()
    this.el.removeEventListener("click", this.onClick)
    this.el.removeEventListener("table-groups:all", this.onAll)
  },
  groupIds() {
    return [...this.el.querySelectorAll(".table-group-toggle")].map(toggle =>
      toggle.getAttribute("aria-controls"),
    )
  },
  render() {
    const ids = this.groupIds()
    for (const id of this.collapsed) if (!ids.includes(id)) this.collapsed.delete(id)

    for (const group of this.el.tBodies) {
      const collapsed = this.collapsed.has(group.id)
      if (group.classList.contains("is-collapsed") !== collapsed) {
        group.classList.toggle("is-collapsed", collapsed)
      }
      const toggle = group.querySelector(".table-group-toggle")
      if (toggle && toggle.getAttribute("aria-expanded") !== `${!collapsed}`) {
        toggle.setAttribute("aria-expanded", `${!collapsed}`)
      }
    }

    // The button sits outside the table, so a patch there isn't seen here: this.js() keeps
    // its label through patches. The style guide mounts the hook without LiveView.
    const button = document.querySelector(`[data-collapse-all="${this.el.id}"]`)
    const all = `${ids.length > 0 && ids.every(id => this.collapsed.has(id))}`
    if (button && button.dataset.allCollapsed !== all) {
      button.dataset.allCollapsed = all
      if (this.js) this.js().setAttribute(button, "data-all-collapsed", all)
    }
  },
}
