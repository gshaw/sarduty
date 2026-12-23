// The error summary after a failed save, <.error_summary>: takes the focus, which scrolls it
// into view, since the button pressed can be a screen or more below it.
export const ErrorSummary = {
  mounted() {
    // LiveView puts the focus back on the button once the reply arrives, so wait a frame.
    requestAnimationFrame(() => this.el.focus())
    // Saved again with nothing changed, the summary stays, and LiveView gives the focus back
    // to what had it at the submit. Log chore's sits beside its form, so the submit bubbles past.
    const around = this.el.closest("form") || this.el.parentElement
    around.addEventListener("submit", () => this.el.isConnected && this.el.focus())
  },
}
