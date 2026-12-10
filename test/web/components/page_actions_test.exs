defmodule Web.Components.PageActionsTest do
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import Web.Components.PageActions

  test "the Add comes first, then the links, and nothing shows with neither" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.page_actions id="actions">
        <:add><button>Add item</button></:add>
        <:action><a href="#">Equipment settings</a></:action>
      </.page_actions>
      """)

    assert html =~
             ~r{<div class="page-actions-row">\s*<button>Add item</button>\s*<ul class="page-actions-list">}

    empty =
      rendered_to_string(~H"""
      <.page_actions id="actions">
        <:add :if={false}><button>Add item</button></:add>
      </.page_actions>
      """)

    refute empty =~ "page-actions"
  end

  # Every table's Add looks the same and sits in the same slot (/styles/page-slots). Half
  # the lists had a grey Add, Equipment had a second button that only went to a page, and
  # the labels were Add item, Add a certificate, and New report.
  test "an Add is one green button, named with a verb and its noun" do
    found =
      for path <- Path.wildcard("lib/**/*.{ex,heex}"),
          [row] <- Regex.scan(~r/<\.page_actions\b.*?<\/\.page_actions>/s, File.read!(path)),
          slots = Regex.scan(~r/<:add\b.*?<\/:add>/s, row),
          problem <- [too_many(slots) | Enum.map(slots, fn [slot] -> add_problem(slot) end)],
          problem,
          do: "#{path}: #{problem}"

    assert found == [], """
    An <:add> takes one green button, named with a verb and the table's noun, such as Add
    item. Make anything else a link in an <:action> (/styles/page-slots):

    #{Enum.join(found, "\n")}
    """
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
      not (tag =~ "variant={:success}") -> "“#{label}” is not green"
      label =~ ~r/^New\b/ -> "“#{label}” starts with New, not a verb"
      label =~ ~r/^\w+ (a|an|the) /i -> "“#{label}” has an article"
      true -> nil
    end
  end
end
