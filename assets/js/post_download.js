// A download link that posts, <.a href method="post" download>, such as Get membership
// letter. phoenix_html submits a form for it, and LiveView closes the page's connection on
// any form it didn't handle, expecting a new page. A download brings none, which would
// leave this page dead, so LiveView never hears of that form. Capture phase, so this runs
// before LiveView's listener.
export function keepPageOnDownload() {
  window.addEventListener("submit", event => {
    const action = CSS.escape(event.target.getAttribute("action"))
    if (document.querySelector(`a[download][data-method][data-to="${action}"]`)) event.stopPropagation()
  }, true)
}
