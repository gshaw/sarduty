defmodule App.Model.CheckTest do
  use App.DataCase, async: true

  import App.DataFixtures

  alias App.Model.Check
  alias App.Model.CheckAnswer
  alias App.Report

  # A report counts in SQL what the item's Checks tab counts in Elixir (#1241).
  test "a report's Problems and Skipped are the counts the app shows" do
    team = team_fixture()
    item = equipment_item_fixture(team)
    member = member_fixture(team)
    checklist = checklist_fixture(team, %{items: [item], lines: "# Outside\nTires"})
    at = ~U[2026-06-14 18:00:00.000000Z]
    mixed = check_fixture(item, checklist, member, %{at: at})
    fine = check_fixture(item, checklist, member, %{at: DateTime.add(at, -1, :day)})

    for {answer, n} <- Enum.with_index([:problem, :skip, :here, :missing], 2) do
      Repo.insert!(%CheckAnswer{
        team_id: team.id,
        check_id: mixed.id,
        position: n,
        text: "Line #{n}",
        answer: answer
      })
    end

    assert {:ok, %{rows: rows}} =
             Report.run(
               "select problem_count, skipped_count from checks order by checked_at desc",
               team
             )

    assert rows == [[2, 1], [0, 0]]

    for {check, [problems, _skipped]} <- Enum.zip([mixed, fine], rows),
        do: assert(check |> Repo.preload(:answers) |> Check.problem_count() == problems)
  end

  test "count_for_item counts the item's own checks" do
    team = team_fixture()
    [item, other] = [equipment_item_fixture(team), equipment_item_fixture(team)]
    member = member_fixture(team)
    checklist = checklist_fixture(team, %{items: [item, other]})
    for item <- [item, item, other], do: check_fixture(item, checklist, member)

    assert Check.count_for_item(item) == 2
  end
end
