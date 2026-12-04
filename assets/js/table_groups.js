// A grouped table's title rows collapse and expand their group (table.ex groups=), and
// its Collapse all button (collapse_all/1) does every group, then says Expand all once
// all are collapsed. Classes and attributes go through this.js(), so the server's renders
// keep them; a group a new search brings in starts open.
export const TableGroups = {
  mounted() {
    this.el.addEventListener("click", event => {
      const toggle = event.target.closest(".table-group-toggle")
      if (toggle) this.collapse([toggle.closest("tbody")], toggle.getAttribute("aria-expanded") === "true")
    })
    this.el.addEventListener("table-groups:all", () => {
      const groups = [...this.el.tBodies]
      this.collapse(groups, !groups.every(group => group.classList.contains("is-collapsed")))
    })
    this.sync()
  },
  updated() {
    this.sync()
  },
  collapse(groups, collapsed) {
    for (const group of groups) {
      if (collapsed) this.js().addClass(group, "is-collapsed")
      else this.js().removeClass(group, "is-collapsed")
      this.js().setAttribute(group.querySelector(".table-group-toggle"), "aria-expanded", `${!collapsed}`)
    }
    this.sync()
  },
  sync() {
    const button = document.querySelector(`[data-collapse-all="${this.el.id}"]`)
    if (!button) return
    const all = [...this.el.tBodies].every(group => group.classList.contains("is-collapsed"))
    this.js().setAttribute(button, "data-all-collapsed", `${all}`)
  },
}
