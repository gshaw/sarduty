// The Calendar's month of dots on a phone: tapping a day scrolls to it in the list. A #
// link would add a Back step that LiveView ignores, so each tap would cost a dead Back.
export const DayScroll = {
  mounted() {
    this.el.addEventListener("click", event => {
      const day = event.target.closest("[data-day]")
      if (day) document.getElementById(day.dataset.day).scrollIntoView()
    })
  },
}
