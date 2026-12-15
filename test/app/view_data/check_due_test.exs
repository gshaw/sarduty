defmodule App.ViewData.CheckDueTest do
  use App.DataCase

  import App.DataFixtures

  alias App.ViewData.CheckDue

  setup do
    team = team_fixture()
    responders = group_fixture(team, %{title: "Responders"})
    inside = member_fixture(team, %{name: "Avery Chen"})
    outside = member_fixture(team, %{name: "Blake Ford"})
    group_member_fixture(responders, inside)
    aed = equipment_item_fixture(team, %{title: "AED"})
    radios = for n <- 1..4, do: equipment_item_fixture(team, %{title: "Radio #{n}"})

    checklist_fixture(team, %{
      name: "AED monthly",
      items: [aed],
      everyone: false,
      group_id: responders.id,
      how_often: :every_4_weeks
    })

    checklist_fixture(team, %{name: "Radio batteries", items: radios, everyone: true})
    %{team: team, inside: inside, outside: outside}
  end

  test "a member of the checklist's group has its items due; one outside it doesn't", ctx do
    due = CheckDue.due_now_for(ctx.team, ctx.inside, DateTime.utc_now())

    assert due |> Enum.map(&{&1.checklist.name, &1.item.title}) |> Enum.sort() == [
             {"AED monthly", "AED"},
             {"Radio batteries", "Radio 1"},
             {"Radio batteries", "Radio 2"},
             {"Radio batteries", "Radio 3"},
             {"Radio batteries", "Radio 4"}
           ]

    outside = CheckDue.due_now_for(ctx.team, ctx.outside, DateTime.utc_now())
    refute Enum.any?(outside, &(&1.checklist.name == "AED monthly"))
    assert length(outside) == 4
  end

  test "an item checked since isn't due", ctx do
    [%{checklist: checklist, item: item} | _] =
      CheckDue.due_now_for(ctx.team, ctx.inside, DateTime.utc_now())

    check_fixture(item, checklist, ctx.inside)
    due = CheckDue.due_now_for(ctx.team, ctx.inside, DateTime.utc_now())
    refute Enum.any?(due, &(&1.item.id == item.id and &1.checklist.id == checklist.id))
  end
end
