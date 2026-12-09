defmodule App.Report.LanguageTest do
  # How to write a report (#803) is built from the code, so it can't drift from it.
  use App.DataCase, async: true

  import App.DataFixtures

  alias App.Report
  alias App.Report.Catalog
  alias App.Report.Formats
  alias App.Report.Language
  alias App.Report.Parser

  test "every clause has an entry" do
    names = Enum.map(Language.clause_entries(), &elem(&1, 0))
    assert names -- ~w(option each) == Parser.clauses() ++ Parser.page_clauses()
  end

  test "every function and date range has an entry" do
    assert Enum.sort(Parser.functions()) ==
             Language.function_entries() |> Map.keys() |> Enum.sort()

    assert Enum.sort(Parser.ranges()) == Language.range_entries() |> Map.keys() |> Enum.sort()
  end

  test "every format is on the page" do
    text = Language.markdown()

    for {_type, formats} <- Formats.by_type(),
        {name, _shows} <- formats,
        do: assert(text =~ "| `#{name}` |")
  end

  test "every subject has a sentence" do
    assert Enum.sort(Catalog.names()) == Language.subject_entries() |> Map.keys() |> Enum.sort()
  end

  test "every field argument has an entry" do
    kinds =
      for subject <- Catalog.subjects(),
          field <- subject.fields,
          arg <- field.args,
          uniq: true,
          do: arg

    assert Enum.sort(kinds) == Language.arg_entries() |> Map.keys() |> Enum.sort()
  end

  test "a period's example is on the page, with each form (#1137)" do
    text = Language.markdown()
    assert text =~ "where started_at = :when"
    assert text =~ "filter when 'Period' default '12mo'"

    for form <- ["`30d`", "`12mo`", "`2026`", "`2025-12-01..2026-11-30`"],
        do: assert(text =~ form, form)
  end

  test "the chart line names each word after the kind (#1186)" do
    {"chart", written, does, _example} = List.keyfind(Language.clause_entries(), "chart", 0)

    for word <- ["compare year", "cumulative", "fill"] do
      assert written =~ "[#{word}]"
      assert does =~ word
    end
  end

  test "every example checks" do
    team = team_fixture()

    for text <- Language.examples() do
      assert {:ok, _plan} = Report.check(text, team, %{"year" => "2026"}), text
    end
  end

  test "every subject and field is on the page" do
    text = Language.markdown()

    for subject <- Catalog.subjects() do
      assert text =~ "### #{subject.name}\n"

      for field <- subject.fields,
          not field.hidden,
          do: assert(text =~ "| `#{Language.field_text(field)}` |")
    end
  end

  test "it says who can read a field, and which choices are everyone's" do
    text = Language.markdown()

    assert text =~ "| `not_seen(days)` | true or false |"
    assert text =~ "Only team admins can read it."
    refute text =~ "Only teams with custom fields have it."
    assert text =~ "Only team admins see Away."
    assert text =~ "Kind. One of Incident, Exercise, Event."
  end
end
