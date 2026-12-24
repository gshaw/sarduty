defmodule Web.ActionOrderTest do
  use ExUnit.Case, async: true

  # Every record's Actions run in one order, so a link is where it was on the last record.
  # The Detail list page in the style guide says why.
  @ranks [
    {~r/^(Publish|Unpublish) /, 0},
    {~r/^Change fields/, 2},
    {~r/^Change tags/, 3},
    {~r/^Apply /, 4},
    {~r/^(Change |Rename)/, 1},
    {~r/^Add activity from/, 6},
    {~r/^(Add|Log|Record) /, 2},
    # A label that says Add or Change by what the record has, such as a template's sections.
    {~r/^\{\w+_label\(/, 2},
    {~r/^Send /, 5},
    {~r/^Open in /, 7},
    {~r/^Delete/, 8}
  ]

  test "every Actions list runs in the style guide's order" do
    lists =
      for path <- Path.wildcard("lib/**/*.{ex,heex}"),
          [list] <- Regex.scan(~r/>Actions<\/dt>.*?<\/ul>/s, File.read!(path)),
          do: {path, Regex.scan(~r/>([^<>]+)<\/\.a>/, list, capture: :all_but_first)}

    assert length(lists) >= 8

    out_of_order =
      for {path, links} <- lists,
          texts = List.flatten(links),
          ranks = Enum.map(texts, &rank/1),
          ranks != Enum.sort(ranks),
          do: "#{path}: #{Enum.join(texts, ", ")}"

    assert out_of_order == [],
           "Order Actions as the style guide's Detail list page says:\n" <>
             Enum.join(out_of_order, "\n")
  end

  test "every Actions link names its record: Delete activity, never Delete" do
    bare =
      for path <- Path.wildcard("lib/**/*.{ex,heex}"),
          [list] <- Regex.scan(~r/>Actions<\/dt>.*?<\/ul>/s, File.read!(path)),
          [text] <- Regex.scan(~r/>([^<>]+)<\/\.a>/, list, capture: :all_but_first),
          text in ~w(Change Rename Delete),
          do: "#{path}: #{text}"

    assert bare == [], "Add the record's noun, as in Delete activity:\n" <> Enum.join(bare, "\n")
  end

  test "every Actions link keeps the arrow, with no icon of its own" do
    icons =
      for path <- Path.wildcard("lib/**/*.{ex,heex}"),
          [list] <- Regex.scan(~r/>Actions<\/dt>.*?<\/ul>/s, File.read!(path)),
          list =~ ~r/\sicon=/,
          do: path

    assert icons == [],
           "An icon takes the arrow's place only on a link on its own (/styles/typography):\n" <>
             Enum.join(icons, "\n")
  end

  defp rank(text) do
    Enum.find_value(@ranks, 6, fn {pattern, rank} -> Regex.match?(pattern, text) && rank end)
  end
end
