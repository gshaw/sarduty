defmodule Web.TabActionsTest do
  @moduledoc """
  A record page's tab action that opens a page is an arrow link, listed in the record's
  Actions too (/styles/tabs). A button that opens a page from a record page is a
  mistake unless it's listed here with why.
  """
  use ExUnit.Case, async: true

  @allowed %{
    "open-team" => "Adminland's team page leaves for the team's own space, beside its title",
    "review-changes" =>
      "a group's next step once its rules would change members, shown only then, beside the preview",
    "add-photo" =>
      "the ID card tab's next step with no photo, among the card's buttons, and in Actions too",
    "file-open" =>
      "a PDF's page on a phone, which shows no frame: Open, under its first page, opens the PDF itself"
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
    These buttons open a page from a record page. Make each an arrow link over or under
    what it changes, and add it to the record's Actions (/styles/tabs):

    #{Enum.join(found, "\n")}
    """
  end

  defp record_page?(source),
    do: source =~ ~r/class="action-list"|<\.member_page\b|def members_tab\b/

  defp button_id(tag) do
    case Regex.run(~r/\bid="([^"]+)"/, tag) do
      [_, id] -> id
      nil -> String.replace(tag, ~r/\s+/, " ")
    end
  end
end
