defmodule Web.TabActionsTest do
  @moduledoc """
  A record page's tab action that opens a page is in the tab's `<.page_actions>`, which
  draws its button, and in the record's Actions too (/styles/tabs). Any other button that
  opens a page from a record page is a mistake unless it's listed here with why.
  """
  use ExUnit.Case, async: true

  @allowed %{
    "review-changes" =>
      "a group's next step once its rules would change members, shown only then, beside the preview",
    "add-photo" =>
      "the ID card tab's next step with no photo, among the card's buttons, and in Actions too",
    "file-open" =>
      "a PDF's page on a phone, which shows no frame: Open, under its first page, opens the PDF itself",
    "download-membership-letter" =>
      "Your membership's download, which opens a PDF, not a page: a button like the tax credit letter's under it",
    ~S"change-off-call-#{@time.id}" =>
      "a table row's own button: each off call time on the Standing tab changes on a page of its own (#1267)",
    ~S"item-checklist-#{checklist.id}-run" =>
      "a table row's own button: each checklist on an item's Checks tab runs on the item, and its name in the sidebar does too"
  }

  test "a record page opens a page from a tab with a link, not a button" do
    found =
      for path <- Path.wildcard("lib/web/live/**/*.ex"),
          source = File.read!(path),
          record_page?(source),
          [tag] <- Regex.scan(~r/<\.button\b[^>]*>/s, source),
          tag =~ ~r/\b(navigate|patch|href)=/,
          id = button_id(tag),
          not Map.has_key?(@allowed, id),
          do: "#{path}: #{id}"

    assert found == [], """
    These buttons open a page from a record page. Make each an <:action> in the tab's
    <.page_actions>, and add it to the record's Actions (/styles/tabs):

    #{Enum.join(found, "\n")}
    """
  end

  defp record_page?(source),
    do: source =~ ~r/class="action-list"|<\.member_page\b|def members_tab\b/

  defp button_id(tag) do
    case Regex.run(~r/\bid=\{?"([^"]+)"/, tag) do
      [_, id] -> id
      nil -> String.replace(tag, ~r/\s+/, " ")
    end
  end
end
