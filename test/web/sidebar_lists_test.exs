defmodule Web.SidebarListsTest do
  use ExUnit.Case, async: true

  # A list of links in a detail list's value (/styles/detail-list#lists): records get the
  # dot (`link-list`), things to do the arrow (`action-list`), so two links never read as
  # one that wrapped (#1231).

  defp sources,
    do: Path.wildcard("lib/web/**/*.{ex,heex}")

  defp bare_link_lists(path) do
    for [dd] <- Regex.scan(~r/<dd\b.*?<\/dd>/s, File.read!(path)),
        [ul, body] <-
          Regex.scan(~r/(<ul\b(?:[^>"{]|"[^"]*"|\{[^}]*\})*>)(.*?)<\/ul>/s, dd,
            capture: :all_but_first
          ),
        body =~ ~r/<(\.a|a|\.link)\b/,
        not (ul =~ ~r/class="[^"]*\b(link-list|action-list)\b/),
        do: ul
  end

  test "every list of links in a dd is a link-list or an action-list" do
    found = for path <- sources(), ul <- bare_link_lists(path), do: "#{path}: #{ul}"

    assert found == [],
           "A dd's list of links needs class link-list or action-list:\n" <>
             Enum.join(found, "\n")
  end

  test "it finds a bare list" do
    path = Path.join(System.tmp_dir!(), "sidebar_lists_#{System.unique_integer([:positive])}.ex")

    File.write!(path, ~S"""
    <dd>
      <ul id="x">
        <li><.a navigate="/a">A</.a></li>
      </ul>
    </dd>
    """)

    on_exit(fn -> File.rm(path) end)
    assert bare_link_lists(path) == [~S(<ul id="x">)]
  end
end
