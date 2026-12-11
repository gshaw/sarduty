defmodule Web.Components.PageActionsTest do
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import Web.Components.PageActions

  @add_verbs ~r/^(Add|Log|Record|Post|Write) /

  # Components that draw a page's own blue or green button, so a page that shows one has
  # no blue row: the panel's Take attendance, a reply, and travel.
  @body_buttons ~w(<.activity_panel)

  # A dialog, the phone's filter sheet, and the bar over checked rows finish their own
  # small task, so their buttons don't count as the page's main one.
  @own_task ~r/<\.(action_bar|dialog|confirm_dialog|filter_sheet)\b.*?<\/\.\1>/s

  describe "the row" do
    test "a primary row's first action is blue and the rest gray, all buttons" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.page_actions id="actions" primary>
          <:action id="add" navigate="/items/new">Add item</:action>
          <:action id="settings" navigate="/items/settings">Equipment settings</:action>
          <:action id="delete" kind={:destructive} phx-click="delete" data-confirm="Delete?">
            Delete item
          </:action>
        </.page_actions>
        """)

      assert html =~ ~r{<a[^>]*href="/items/new"[^>]*class="btn btn-primary"}
      assert html =~ ~r{<a[^>]*href="/items/settings"[^>]*class="btn btn-secondary"}
      assert html =~ ~r{<button[^>]*class="[^"]*btn btn-secondary"[^>]*data-confirm="Delete\?"}
      assert html =~ ~s(id="delete")
      assert html =~ ~s(phx-click="delete")
      assert length(Regex.scan(~r/btn-primary/, html)) == 1
    end

    test "no blue without primary, in a foot row, beside a green Add, or on an external or destructive first action" do
      assigns = %{}

      rows = [
        rendered_to_string(~H"""
        <.page_actions id="later">
          <:action id="a" navigate="/a">Add certificate</:action>
        </.page_actions>
        """),
        rendered_to_string(~H"""
        <.page_actions id="foot" primary foot>
          <:action id="a" navigate="/a">Save as report</:action>
        </.page_actions>
        """),
        rendered_to_string(~H"""
        <.page_actions id="add" primary>
          <:add><button class="btn btn-success">Add to group</button></:add>
          <:action id="a" navigate="/a">All members</:action>
        </.page_actions>
        """),
        rendered_to_string(~H"""
        <.page_actions id="external" primary>
          <:action id="a" href="https://d4h.example" kind={:external}>Open D4H</:action>
          <:action id="b" navigate="/b">Equipment settings</:action>
        </.page_actions>
        """),
        rendered_to_string(~H"""
        <.page_actions id="destructive" primary>
          <:action id="a" kind={:destructive} phx-click="delete">Delete report</:action>
        </.page_actions>
        """)
      ]

      for html <- rows, do: refute(html =~ "btn-primary", html)

      external = Enum.at(rows, 3)
      assert external =~ ~s(target="_blank")
      assert external =~ "external-link"
    end

    test "nothing shows with no byline, Add, or action" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.page_actions id="actions" primary>
          <:action :if={false} id="a" navigate="/a">Add item</:action>
        </.page_actions>
        """)

      refute html =~ "page-actions"
    end
  end

  # Gerry, 2026-12-11: arrow links in a row were "kind of buried", so the row is buttons.
  test "an action row holds no arrow link, only each action's words" do
    found =
      for {path, row} <- rows(),
          {_attrs, label} <- actions(row),
          label =~ ~r/<(\.a|\.link|a|\.button)\b/,
          do: "#{path}: #{String.slice(label, 0, 60)}"

    assert found == [], """
    Give each <:action> its id and navigate, href, or phx-click, and only its words inside.
    The row draws the buttons (/styles/page-actions):

    #{Enum.join(found, "\n")}
    """
  end

  test "one blue row on a page, and it is the page's first" do
    found =
      for {path, segment} <- segments(),
          problem <- primary_problems(path, segment),
          do: "#{path}: #{problem}"

    assert found == [], """
    The first action row above a page's content takes `primary`, and no other row does. A
    component's row takes it from its page (/styles/page-actions):

    #{Enum.join(found, "\n")}
    """
  end

  test "no blue row on a page that shows a blue or green button of its own" do
    found =
      for {path, segment} <- segments(),
          body = segment |> strip(@own_task) |> strip(~r/<\.page_actions\s.*?<\/\.page_actions>/s),
          body =~ ~r/variant=\{:(primary|success)\}/ or Enum.any?(@body_buttons, &(body =~ &1)),
          {opening, _row} <- segment_rows(segment),
          always_primary?(opening),
          do: path

    assert found == [], """
    These pages already have a blue or green button, so their action rows are gray. Set
    `primary` from whether that button shows (/styles/page-actions): #{inspect(found)}
    """
  end

  test "a foot row is never blue" do
    found =
      for {path, row} <- rows(),
          opening = opening(row),
          opening =~ ~r/\sfoot\b/ and opening =~ ~r/\sprimary\b/,
          do: path

    assert found == [], "A row at the foot of a list is always gray: #{inspect(found)}"
  end

  test "Delete and Archive are destructive and last, and a link out of the app is external" do
    found =
      for {path, row} <- rows(),
          problem <- kind_problems(actions(row)),
          do: "#{path}: #{problem}"

    assert found == [], """
    Mark Delete and Archive kind={:destructive}, last in the row, and a link that leaves
    the app kind={:external}. Neither is ever blue (/styles/page-actions):

    #{Enum.join(found, "\n")}
    """
  end

  # Gerry, 2026-12-10: green Adds on Activities, Templates and Equipment only opened
  # another page, so a green button meant both "adds it here" and "takes you there".
  test "an <:add> is one green button that adds in place, named with a verb and its noun" do
    found =
      for {path, row} <- rows(),
          slots = Regex.scan(~r/<:add\b.*?<\/:add>/s, row),
          problem <- [too_many(slots) | Enum.map(slots, fn [slot] -> add_problem(slot) end)],
          problem,
          do: "#{path}: #{problem}"

    assert found == [], """
    An <:add> takes one green button that adds the row without leaving the page, named
    with a verb and the table's noun, such as Add to group. An Add that opens a page is an
    <:action>, first in the row (/styles/page-slots):

    #{Enum.join(found, "\n")}
    """
  end

  test "an Add that opens a page comes first, and one that adds in place is green" do
    found =
      for {path, row} <- rows(),
          problem <- add_action_problems(actions(row)),
          do: "#{path}: #{problem}"

    assert found == [], """
    An Add that opens a page is the first <:action>. One that adds the row without leaving
    the page is a green button in the <:add> (/styles/page-slots):

    #{Enum.join(found, "\n")}
    """
  end

  test "no green button opens a page to add something" do
    found =
      for path <- Path.wildcard("lib/**/*.{ex,heex}"),
          [_, tag, label] <-
            Regex.scan(~r/(<\.button\b[^>]*>)\s*(.*?)\s*<\/\.button>/s, File.read!(path)),
          tag =~ "variant={:success}",
          opens_page?(tag),
          label =~ @add_verbs,
          do: "#{path}: #{label}"

    assert found == [],
           "Make an Add that opens a page an <:action> in its row, not a green button " <>
             "(/styles/page-slots#looks): #{inspect(found)}"
  end

  # Gerry, 2026-12-10: a button at a title's trailing end makes it arbitrary what is
  # leading aligned and what is trailing aligned. <.heading_row> did that, and is gone.
  test "nothing sits beside a title or a heading" do
    beside = ~r/class="[^"]*\b(justify-between|heading-row)\b[^"]*"[^>]*>\s*<h[1-6]\b/

    in_a_row =
      ~r/class="(?![^"]*\bflex-col\b)[^"]*\bflex\b[^"]*"[^>]*>\s*<h[1-6]\b.*?<\/h[1-6]>\s*<(?!\/)/s

    found =
      for path <- Path.wildcard("lib/**/*.{ex,heex}"),
          source = File.read!(path),
          source =~ beside or source =~ in_a_row,
          do: path

    assert found == [],
           "Put a heading's actions under it with <.page_actions>, and a note under it " <>
             "as a hint (/styles/page-slots): #{inspect(found)}"
  end

  test "a page with a sidebar keeps its record's actions in the sidebar" do
    verbs = ~w(Change Rename Restore Archive Delete)

    found =
      for path <- Path.wildcard("lib/**/*.{ex,heex}"),
          source = File.read!(path),
          source =~ ~s(class="content-1/3") or source =~ "<.member_page",
          [row] <- Regex.scan(~r/<\.page_actions\s.*?<\/\.page_actions>/s, source),
          {_attrs, label} <- actions(row),
          [verb] <- Regex.scan(~r/^(\w+) /, label, capture: :all_but_first),
          verb in verbs,
          do: path

    assert found == [],
           "Put one record's actions in its sidebar's Actions (/styles/page-slots): " <>
             inspect(Enum.uniq(found))
  end

  defp sources do
    for path <- Path.wildcard("lib/**/*.{ex,heex}"),
        source = File.read!(path),
        source =~ "<.page_actions",
        do: {path, source}
  end

  defp rows do
    for {path, source} <- sources(), {_opening, row} <- segment_rows(source), do: {path, row}
  end

  # A LiveView with several render clauses draws one of them, so each is its own page. The
  # style guide's examples are each a page of their own.
  defp segments do
    for {path, source} <- sources(),
        not String.starts_with?(path, "lib/web/controllers/style_guide_html/"),
        segment <- String.split(source, ~r/(?=\bdef render\()/),
        segment =~ "<.page_actions",
        do: {path, segment}
  end

  defp segment_rows(source) do
    for [row] <- Regex.scan(~r/<\.page_actions\s.*?<\/\.page_actions>/s, source),
        do: {opening(row), row}
  end

  defp opening(row), do: row |> tags("<.page_actions") |> hd() |> elem(0)

  defp actions(row) do
    for {attrs, rest} <- tags(row, "<:action") do
      [label | _] = String.split(rest, "</:action>", parts: 2)
      {attrs, String.trim(label)}
    end
  end

  # Each tag's attributes, up to the > outside any {…} or "…", and what follows it.
  defp tags(source, tag) do
    source
    |> String.split(tag)
    |> tl()
    |> Enum.filter(&(&1 =~ ~r/^[\s>]/))
    |> Enum.map(&split_tag(&1, 0, nil, ""))
  end

  defp split_tag(<<">", rest::binary>>, 0, nil, acc), do: {acc, rest}

  defp split_tag(<<"{", rest::binary>>, depth, nil, acc),
    do: split_tag(rest, depth + 1, nil, acc <> "{")

  defp split_tag(<<"}", rest::binary>>, depth, nil, acc),
    do: split_tag(rest, depth - 1, nil, acc <> "}")

  defp split_tag(<<"\"", rest::binary>>, 0, nil, acc),
    do: split_tag(rest, 0, :quote, acc <> "\"")

  defp split_tag(<<"\"", rest::binary>>, 0, :quote, acc), do: split_tag(rest, 0, nil, acc <> "\"")

  defp split_tag(<<c::utf8, rest::binary>>, depth, q, acc),
    do: split_tag(rest, depth, q, acc <> <<c::utf8>>)

  defp split_tag("", _depth, _q, acc), do: {acc, ""}

  defp strip(source, regex), do: String.replace(source, regex, "")

  defp always_primary?(opening), do: opening =~ ~r/\sprimary(\s|$|=\{true\})/

  defp primary_problems(path, segment) do
    openings = for {opening, _row} <- segment_rows(segment), do: opening
    fixed = Enum.filter(openings, &always_primary?/1)

    Enum.filter(
      [
        String.starts_with?(path, "lib/web/components/") and fixed != [] and
          "a component's row takes primary from its page, as an attr",
        length(fixed) > 1 and "#{length(fixed)} rows are primary",
        Enum.any?(Enum.drop(openings, 1), &always_primary?/1) and
          "a row after the first is primary"
      ],
      &is_binary/1
    )
  end

  defp kind_problems(actions), do: destructive_problems(actions) ++ external_problems(actions)

  defp destructive_problems(actions) do
    unmarked =
      for {attrs, label} <- actions,
          label =~ ~r/^(Delete|Archive)\b/,
          not destructive?(attrs),
          do: "“#{label}” is not kind={:destructive}"

    last? =
      actions
      |> Enum.map(fn {attrs, _label} -> destructive?(attrs) end)
      |> Enum.drop_while(&(!&1))
      |> Enum.all?()

    if last?, do: unmarked, else: ["an action comes after Delete or Archive" | unmarked]
  end

  defp destructive?(attrs), do: attrs =~ "kind={:destructive}"

  defp external_problems(actions) do
    for {attrs, label} <- actions,
        attrs =~ ~r/href=\{?"https?:|href=\{D4H\.build_url/,
        not (attrs =~ "kind={:external}"),
        do: "“#{label}” leaves the app but is not kind={:external}"
  end

  defp add_action_problems(actions) do
    adds = Enum.map(actions, fn {_attrs, label} -> label =~ @add_verbs end)

    order =
      if adds != Enum.sort(adds, :desc),
        do: ["an Add comes after another action: #{Enum.map_join(actions, ", ", &elem(&1, 1))}"],
        else: []

    in_place =
      for {attrs, label} <- actions,
          label =~ @add_verbs,
          not opens_page?(attrs),
          do: "“#{label}” adds in place, so it is a green button in the <:add>"

    named =
      for {_attrs, label} <- actions,
          label =~ @add_verbs,
          problem = name_problem(label),
          do: problem

    order ++ in_place ++ named
  end

  defp opens_page?(tag), do: tag =~ ~r/\b(navigate|href|patch)=/

  defp too_many(slots) when length(slots) > 1, do: "#{length(slots)} Adds in one row"
  defp too_many(_slots), do: nil

  defp add_problem(slot) do
    buttons =
      for [_, tag, label] <- Regex.scan(~r/(<\.button\b[^>]*>)(.*?)<\/\.button>/s, slot),
          do: {tag, String.trim(label)}

    case buttons do
      [{tag, label}] -> label_problem(tag, label)
      [] -> "no <.button> in it"
      many -> "#{length(many)} buttons: #{Enum.map_join(many, ", ", &elem(&1, 1))}"
    end
  end

  defp label_problem(tag, label) do
    cond do
      opens_page?(tag) -> "“#{label}” opens a page, so it is an <:action>"
      not (tag =~ "variant={:success}") -> "“#{label}” is not green"
      true -> name_problem(label)
    end
  end

  defp name_problem(label) do
    cond do
      label =~ ~r/^New\b/ -> "“#{label}” starts with New, not a verb"
      label =~ ~r/^\w+ (a|an|the) /i -> "“#{label}” has an article"
      true -> nil
    end
  end
end
