defmodule Web.Components.HeadingRowTest do
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import Web.Components.HeadingRow

  test "the note and action go after the heading, and nothing when there are none" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.heading_row>
        <h2 class="heading">Members</h2>
        <:note>4 sent</:note>
        <:action><button>Add members</button></:action>
      </.heading_row>
      """)

    assert html =~ ~r{<h2 class="heading">Members</h2>\s*<div class="heading-row-end">}
    assert html =~ ~s(<span class="hint">4 sent</span>)

    bare = rendered_to_string(~H|<.heading_row>
  <h2>Members</h2>
</.heading_row>|)
    refute bare =~ "heading-row-end"
  end

  # One way to put an action beside a heading (#444): the component, never the class.
  test "only <.heading_row> makes a heading row" do
    by_hand =
      for path <- Path.wildcard("lib/**/*.{ex,heex}"),
          path != "lib/web/components/heading_row.ex",
          File.read!(path) =~ ~r/class="[^"]*\bheading-row\b/,
          do: path

    assert by_hand == [], "Use <.heading_row> in: #{inspect(by_hand)}"
  end

  # A heading row's action is for its list, such as Add item. One record's actions go in
  # its sidebar's Actions or, with no sidebar, <.page_actions> under its title.
  test "no heading row holds an action about one record" do
    verbs = ~w(Change Rename Restore Archive Delete)

    found =
      for path <- Path.wildcard("lib/**/*.{ex,heex}"),
          [row] <- Regex.scan(~r/<\.heading_row.*?<\/\.heading_row>/s, File.read!(path)),
          [action] <- Regex.scan(~r/<:action.*?<\/:action>/s, row),
          [verb] <- Regex.scan(~r/>\s*(\w+) \w+\s*</, action, capture: :all_but_first),
          verb in verbs,
          do: path

    assert found == [],
           "Put one record's actions under its title with <.page_actions>, or in its " <>
             "sidebar's Actions (/styles/heading-row): #{inspect(Enum.uniq(found))}"
  end

  # A list page's title row holds one button, the list's Add, in green; under tabs the
  # tab's lead is the title row (/styles/list-page). Half the lists had a grey Add, and
  # Equipment a second button that only went to a page. Its label is a verb and the
  # list's noun: the lists had Add item, Add a certificate, and New report. A title row's
  # other button is listed here by id with why.
  @not_an_add %{
    "refresh-all" => "Adminland's Teams runs every team's refresh, and adds nothing",
    "open-team" => "Adminland's team page leaves for the team's own space, beside its title"
  }

  test "a title row holds one button, the list's Add, in green" do
    found =
      for path <- Path.wildcard("lib/**/*.{ex,heex}"),
          [row] <- Regex.scan(~r/<\.heading_row.*?<\/\.heading_row>/s, File.read!(path)),
          row =~ ~r/<h1 class="title|<p class="lead/,
          problem = title_row_problem(row),
          do: "#{path}: #{problem}"

    assert found == [], """
    A title row takes one green button, the list's Add, named with a verb and the list's
    noun, such as Add item. Make anything else that opens a page a link in
    <.page_actions> under it (/styles/list-page):

    #{Enum.join(found, "\n")}
    """
  end

  defp title_row_problem(row) do
    buttons =
      for [_, tag, label] <- Regex.scan(~r/(<\.button\b[^>]*>)(.*?)<\/\.button>/s, row),
          not Map.has_key?(@not_an_add, button_id(tag)),
          do: {tag, String.trim(label)}

    case buttons do
      [] -> nil
      [{tag, label}] -> add_problem(tag, label)
      many -> "#{length(many)} buttons: #{Enum.map_join(many, ", ", &button_id(elem(&1, 0)))}"
    end
  end

  defp add_problem(tag, label) do
    cond do
      not (tag =~ "variant={:success}") -> "#{button_id(tag)} is not green"
      label =~ ~r/^New\b/ -> "“#{label}” starts with New, not a verb"
      label =~ ~r/^\w+ (a|an|the) /i -> "“#{label}” has an article"
      true -> nil
    end
  end

  defp button_id(tag) do
    case Regex.run(~r/\bid="([^"]+)"/, tag) do
      [_, id] -> id
      nil -> String.replace(tag, ~r/\s+/, " ")
    end
  end
end
