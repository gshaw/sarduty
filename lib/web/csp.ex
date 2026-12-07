defmodule Web.CSP do
  @moduledoc """
  The one Content-Security-Policy, for every page on both hosts, enforced. It only has
  directives no real page of ours can trip: no plugins (`<object>`, `<embed>`), no
  `<base>` pointing elsewhere, and no framing by other sites.

  It has no `script-src`. A month of report-only reports (Nov 2026) found nothing of SAR
  Duty's that one would block, only browser extensions, and enforcing it could break a
  page on an old device without anyone hearing. HEEx escaping keeps injected script out
  instead. Templates still have no inline JS (Web.CSPTest refuses it), so a `script-src`
  can come back without rework.
  """

  def policy, do: "object-src 'none'; base-uri 'self'; frame-ancestors 'self'"

  def headers, do: %{"content-security-policy" => policy()}
end
