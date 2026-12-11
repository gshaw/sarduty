defmodule Web.Components.PageActionsTest do
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import Web.Components.PageActions

  @add_verbs ~r/^(Add|Log|Record|Post|Write) /

  test "the green Add comes first, then the links, and nothing shows with neither" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.page_actions id="actions">
        <:add><button>Add to group</button></:add>
        <:action><a href="#">All members</a></:action>
      </.page_actions>
      """)

    assert html =~
             ~r{<div class="page-actions-row">\s*<button>Add to group</button>\s*<ul class="page-actions-list">}

    empty =
      rendered_to_string(~H"""
      <.page_actions id="actions">
        <:add :if={false}><button>Add to group</button></:add>
      </.page_actions>
      """)

    refute empty =~ "page-actions"
  end

  # Gerry, 2026-12-10: green Adds on Activities, Templates and Equipment only opened
  # another page, so a green button meant both "adds it here" and "takes you there".
  # Green adds the row without leaving the page; an Add that opens a page is a link.
  test "an <:add> is one green button that adds in place, named with a verb and its noun" do
    found =
      for {path, row} <- page_actions(),
          slots = Regex.scan(~r/<:add\b.*?<\/:add>/s, row),
          problem <- [too_many(slots) | Enum.map(slots, fn [slot] -> add_problem(slot) end)],
          problem,
          do: "#{path}: #{problem}"

    assert found == [], """
    An <:add> takes one green button that adds the row without leaving the page, named
    with a verb and the table's noun, such as Add to group. An Add that opens a page is an
    arrow link, first in the <:action>s (/styles/page-slots):

    #{Enum.join(found, "\n")}
    """
  end

  test "an Add that opens a page is the first arrow link, and one that adds in place is green" do
    found =
      for {path, row} <- page_actions(),
          links = action_links(row),
          problem <- link_problems(links),
          do: "#{path}: #{problem}"

    assert found == [], """
    An Add that opens a page is an arrow link before any other link. One that adds the row
    without leaving the page is a green button in the <:add> (/styles/page-slots):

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
           "Make an Add that opens a page an arrow link, not a green button " <>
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
          [actions] <- Regex.scan(~r/<\.page_actions.*?<\/\.page_actions>/s, source),
          [verb] <- Regex.scan(~r/>\s*(\w+) [\w ]+\s*<\/\.a>/, actions, capture: :all_but_first),
          verb in verbs,
          do: path

    assert found == [],
           "Put one record's actions in its sidebar's Actions (/styles/page-slots): " <>
             inspect(Enum.uniq(found))
  end

  defp page_actions do
    for path <- Path.wildcard("lib/**/*.{ex,heex}"),
        [row] <- Regex.scan(~r/<\.page_actions\b.*?<\/\.page_actions>/s, File.read!(path)),
        do: {path, row}
  end

  defp action_links(row) do
    for [slot] <- Regex.scan(~r/<:action\b.*?<\/:action>/s, row),
        [_, tag, label] <- Regex.scan(~r/(<\.a\b[^>]*>)\s*(.*?)\s*<\/\.a>/s, slot),
        do: {tag, label}
  end

  defp link_problems(links) do
    adds = Enum.map(links, fn {_tag, label} -> label =~ @add_verbs end)

    order =
      if adds != Enum.sort(adds, :desc),
        do: ["an Add comes after another link: #{Enum.map_join(links, ", ", &elem(&1, 1))}"],
        else: []

    in_place =
      for {tag, label} <- links,
          label =~ @add_verbs,
          not opens_page?(tag),
          do: "“#{label}” adds in place, so it is a green button in the <:add>"

    named =
      for {_tag, label} <- links, label =~ @add_verbs, problem = name_problem(label), do: problem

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
      opens_page?(tag) -> "“#{label}” opens a page, so it is an arrow link in an <:action>"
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
