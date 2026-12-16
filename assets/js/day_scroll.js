// The Calendar's month of dots on a phone: tapping a day scrolls to it in the list. A #
// link would add a Back step that LiveView ignores, so each tap would cost a dead Back.
export const DayScroll = {
  mounted() {
    this.el.addEventListener("click", event => {
      const day = event.target.closest("[data-day]")
      if (!day) return

      const row = document.getElementById(day.dataset.day)
      row.scrollIntoView()
      // A short list can't scroll, so the colour is what shows which day was tapped.
      row.animate({backgroundColor: ["var(--shade-1)", "transparent"]}, {duration: 1500, easing: "ease-in"})
    })
  },
}
