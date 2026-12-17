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
    radios = for n <- [10, 4, 3, 2], do: equipment_item_fixture(team, %{title: "Radio #{n}"})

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

    assert Enum.map(due, &{&1.checklist.name, &1.item.title}) == [
             {"AED monthly", "AED"},
             {"Radio batteries", "Radio 2"},
             {"Radio batteries", "Radio 3"},
             {"Radio batteries", "Radio 4"},
             {"Radio batteries", "Radio 10"}
           ]

    outside = CheckDue.due_now_for(ctx.team, ctx.outside, DateTime.utc_now())
    refute Enum.any?(outside, &(&1.checklist.name == "AED monthly"))
    assert length(outside) == 4
  end

  test "of items due the same day, the soonest is the first by name", ctx do
    now = DateTime.utc_now()
    %{checklist: checklist} = ctx.team |> CheckDue.due_now_for(ctx.outside, now) |> hd()
    entry = CheckDue.load(ctx.team, [checklist], now)[checklist.id]

    assert {_due, %{title: "Radio 2"}} = CheckDue.soonest(entry)
  end

  test "an item checked since isn't due", ctx do
    [%{checklist: checklist, item: item} | _] =
      CheckDue.due_now_for(ctx.team, ctx.inside, DateTime.utc_now())

    check_fixture(item, checklist, ctx.inside)
    due = CheckDue.due_now_for(ctx.team, ctx.inside, DateTime.utc_now())
    refute Enum.any?(due, &(&1.item.id == item.id and &1.checklist.id == checklist.id))
  end
end
