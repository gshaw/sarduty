// Which groups are collapsed lives here, not in the DOM: a LiveView patch re-renders the
// rows' classes and the buttons' aria-expanded, and the observer puts them back before the
// next paint. `flipped` is the groups that differ from how the table opens, collapsed or
// not (data-collapsed). A long list opens collapsed, and the tab remembers what people
// opened in it, so Back from an item lands on the list as they left it.
export const TableGroups = {
  mounted() {
    this.start()
    this.onClick = event => {
      const toggle = event.target.closest(".table-group-toggle")
      if (!toggle) return
      const id = toggle.getAttribute("aria-controls")
      if (!this.flipped.delete(id)) this.flipped.add(id)
      this.store()
      this.render()
    }
    this.onAll = () => {
      const ids = this.groupIds()
      const collapse = !ids.every(id => this.collapsed(id))
      for (const id of ids) {
        if (collapse === this.opensCollapsed) this.flipped.delete(id)
        else this.flipped.add(id)
      }
      this.store()
      this.render()
    }
    this.el.addEventListener("click", this.onClick)
    this.el.addEventListener("table-groups:all", this.onAll)
    this.observer = new MutationObserver(() => this.render())
    this.observer.observe(this.el, {
      subtree: true,
      childList: true,
      attributes: true,
      attributeFilter: ["class", "aria-expanded", "data-collapsed"],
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
  start() {
    this.opensCollapsed = this.el.dataset.collapsed === "true"
    this.flipped = new Set(this.opensCollapsed ? this.stored() : [])
  },
  collapsed(id) {
    return this.opensCollapsed !== this.flipped.has(id)
  },
  groupIds() {
    return [...this.el.querySelectorAll(".table-group-toggle")].map(toggle =>
      toggle.getAttribute("aria-controls"),
    )
  },
  render() {
    if (this.opensCollapsed !== (this.el.dataset.collapsed === "true")) this.start()
    const ids = this.groupIds()

    // A group that loses its button, as when a search leaves one group, opens again.
    if (!this.opensCollapsed) {
      for (const id of this.flipped) if (!ids.includes(id)) this.flipped.delete(id)
    }

    for (const group of this.el.tBodies) {
      const toggle = group.querySelector(".table-group-toggle")
      const collapsed = toggle !== null && this.collapsed(group.id)
      if (group.classList.contains("is-collapsed") !== collapsed) {
        group.classList.toggle("is-collapsed", collapsed)
      }
      if (toggle && toggle.getAttribute("aria-expanded") !== `${!collapsed}`) {
        toggle.setAttribute("aria-expanded", `${!collapsed}`)
      }
    }

    // The button sits outside the table, so a patch there isn't seen here: this.js() keeps
    // its label through patches. The style guide mounts the hook without LiveView.
    const button = document.querySelector(`[data-collapse-all="${this.el.id}"]`)
    const all = `${ids.length > 0 && ids.every(id => this.collapsed(id))}`
    if (button && button.dataset.allCollapsed !== all) {
      button.dataset.allCollapsed = all
      if (this.js) this.js().setAttribute(button, "data-all-collapsed", all)
    }
  },
  key() {
    return `table-groups:${location.pathname}#${this.el.id}`
  },
  stored() {
    try {
      return JSON.parse(sessionStorage.getItem(this.key())) || []
    } catch {
      return []
    }
  },
  store() {
    if (!this.opensCollapsed) return
    try {
      sessionStorage.setItem(this.key(), JSON.stringify([...this.flipped]))
    } catch {
      // Private browsing can refuse storage; the groups open collapsed again next time.
    }
  },
}
