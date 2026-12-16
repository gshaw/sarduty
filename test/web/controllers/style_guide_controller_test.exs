defmodule Web.StyleGuideControllerTest do
  use Web.ConnCase

  alias Web.StyleGuideHTML

  test "GET /styles shows About, the first page in Foundations", %{conn: conn} do
    html = html_response(get(conn, ~p"/styles"), 200)
    assert html =~ "<h1>About</h1>"
    assert count(html, ~s(#side-nav #side-nav-foundations.is-open)) == 1
    assert count(html, ~s(#side-nav #side-nav-index[aria-current="page"])) == 1
  end

  test "the logo goes to the home page", %{conn: conn} do
    assert html_response(get(conn, ~p"/styles/forms"), 200) =~ ~s(<a href="/" class="brand">)
  end

  test "combobox takes members, and You is not a status tag", %{conn: conn} do
    html = html_response(get(conn, ~p"/styles/combobox"), 200)
    [when_to_use, when_not] = String.split(html, "When not to use")
    assert when_to_use =~ "or members. Add members and Who did it"
    refute when_not |> String.split("How it works") |> hd() =~ "members"

    html = html_response(get(conn, ~p"/styles/tag"), 200)
    assert html =~ "You marks the person reading"
    assert html =~ "Team admin, You"
    refute html =~ "This is you"
  end

  defp count(html, selector),
    do: html |> LazyHTML.from_document() |> LazyHTML.query(selector) |> Enum.count()

  test "the side nav lists the groups, the open one marked, then its pages", %{conn: conn} do
    html = html_response(get(conn, ~p"/styles/button"), 200)

    assert count(html, ~s(#side-nav #side-nav-components.is-open)) == 1
    assert count(html, ~s(#side-nav #side-nav-button[aria-current="page"])) == 1
    assert count(html, ~s(#side-nav #side-nav-patterns)) == 1
    assert count(html, ~s(#side-nav #side-nav-colour)) == 0
    assert count(html, ~s(#phone-menu #phone-nav-components.is-open)) == 1
  end

  test "breadcrumbs lead back to the group and About", %{conn: conn} do
    html = html_response(get(conn, ~p"/styles/button"), 200)
    assert count(html, ~s(.breadcrumbs a[href="/styles"])) == 1
    assert count(html, ~s(.breadcrumbs a[href="/styles/components"])) == 1
    assert count(html, ~s(.breadcrumbs [aria-current="page"])) == 1

    html = html_response(get(conn, ~p"/styles/components"), 200)
    assert count(html, ~s(.breadcrumbs a[href="/styles"])) == 1
    assert count(html, ~s(.breadcrumbs a[href="/styles/components"])) == 0

    html = html_response(get(conn, ~p"/styles"), 200)
    assert count(html, ~s(.breadcrumbs a[href="/styles"])) == 0
    assert count(html, ~s(.breadcrumbs a[href="/styles/foundations"])) == 1
  end

  test "the bar has Log in for a visitor and the switcher once logged in", %{conn: conn} do
    html = html_response(get(conn, ~p"/styles/button"), 200)
    assert count(html, "#nav-login") == 1
    assert count(html, "#team-switcher") == 0

    admin = App.AccountsFixtures.user_fixture(%{is_admin: true})
    html = conn |> log_in_user(admin) |> get(~p"/styles/button") |> html_response(200)
    assert count(html, "#nav-login") == 0
    assert count(html, "#team-switcher #switch-admin") == 1
    assert count(html, "#account-menu") == 1
  end

  test "every group lists its pages", %{conn: conn} do
    for {group, title, _about, pages} <- StyleGuideHTML.groups() do
      html = html_response(get(conn, StyleGuideHTML.page_path(group)), 200)
      assert html =~ "<h1>#{title}</h1>"

      for {page, _title, _about} <- pages do
        assert html =~ ~s(href="#{StyleGuideHTML.page_path(page)}")
      end
    end
  end

  test "every page in the guide renders", %{conn: conn} do
    for {_group, _title, _about, pages} <- StyleGuideHTML.groups(),
        {page, title, _about} <- pages do
      html = html_response(get(conn, StyleGuideHTML.page_path(page)), 200)
      assert html =~ "<title>#{title} · SAR Duty style guide</title>"
    end
  end

  test "the Icons page lists every icon in assets/icons, and the app uses each one" do
    files = for path <- Path.wildcard("assets/icons/*.svg"), do: Path.basename(path, ".svg")
    listed = for {name, _use} <- StyleGuideHTML.icons(), do: name

    assert Enum.sort(listed) == Enum.sort(files),
           "StyleGuideHTML.icons/0 lists one row per file in assets/icons"

    # <.icon> refuses a name with no file. This is the other way: a file nothing uses, found
    # as its name in quotes on a line that mentions an icon, or as its variable in the CSS.
    lines =
      for path <- Path.wildcard("lib/**/*.{ex,heex}"),
          not String.contains?(path, "style_guide"),
          line <- path |> File.read!() |> String.split("\n"),
          line =~ "icon",
          do: line

    css = for path <- Path.wildcard("assets/css/**/*.css"), do: File.read!(path)

    unused =
      Enum.reject(files, fn name ->
        Enum.any?(lines, &(&1 =~ ~s("#{name}"))) or
          Enum.any?(css, &(&1 =~ "var(--icon-#{name})"))
      end)

    assert unused == [], "Nothing uses these; delete them from assets/icons: #{inspect(unused)}"
  end

  test "the Values page shows every Service.Format function", %{conn: conn} do
    shown =
      for {_section, _about, rows} <- StyleGuideHTML.values(), {name, _, _} <- rows, do: name

    missing =
      Service.Format.__info__(:functions) |> Keyword.keys() |> Enum.uniq() |> Kernel.--(shown)

    assert missing == [], "Add these to StyleGuideHTML.values/0: #{inspect(missing)}"
    assert html_response(get(conn, ~p"/styles/values"), 200) =~ ~s(id="value-days-1")
  end

  test "the Table page counts rows: a line from 6, none for a short table (#1190)", %{
    conn: conn
  } do
    html = html_response(get(conn, ~p"/styles/table"), 200)
    assert count(html, "#count") == 1
    assert count(html, "#sample-count-long tr") == 6
    assert count(html, "#sample-count-line") == 1
    assert html =~ "6 items"
    assert count(html, "#sample-count-short tr") == 2
    refute html =~ "2 models"

    for words <- [
          "has no number",
          "no total",
          "only in amber",
          "6 rows or more get the line",
          "no line and no 0",
          "stays for screen",
          "Fields tables get no line",
          "Count tiles are the count",
          "keeps its line at any size",
          "Here now · 6",
          "Archived · 3",
          "title rows"
        ] do
      assert html =~ words
    end
  end

  test "File drop's list renders the Files tab's own Add row", %{conn: conn} do
    html = html_response(get(conn, ~p"/styles/file-drop"), 200)
    assert count(html, "#list-drop-demo-actions #list-drop-demo-add.btn-success") == 1
    assert count(html, "#list-drop-demo-actions #list-drop-demo-admins-only[type=checkbox]") == 1
    assert html =~ ~s(&lt;.list_drop id="files")
  end

  test "page paths use dashes", %{conn: conn} do
    assert html_response(get(conn, ~p"/styles/side-nav"), 200) =~ "<h1>Side navigation</h1>"
    assert_error_sent 404, fn -> get(conn, "/styles/side_nav") end
  end

  test "an unknown page is not found", %{conn: conn} do
    assert_error_sent 404, fn -> get(conn, "/styles/nope") end
    assert_error_sent 404, fn -> get(conn, "/styles/index") end
  end
end
