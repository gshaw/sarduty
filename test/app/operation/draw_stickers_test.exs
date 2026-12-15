defmodule App.Operation.DrawStickersTest do
  use ExUnit.Case, async: true

  alias App.Model.EquipmentItem
  alias App.Model.Team
  alias App.Operation.DrawStickers

  @team %Team{subdomain: "coastrange", name: "Coast Range SAR"}

  defp item(id, title), do: %EquipmentItem{id: id, title: title}

  test "12 items, one covered by 2 checklists, print on 2 sheets with one label each (#407 DW13)" do
    items = for n <- 1..12, do: item(n, "PFD #{n}")
    covered_twice = item(3, "PFD 3")

    assert [first, second] = DrawStickers.sheets(@team, [covered_twice | items])
    assert length(first) == 10
    assert length(second) == 2

    labels = first ++ second
    assert Enum.count(labels, &(&1.name == "PFD 3")) == 1

    for %{name: "PFD " <> n, url: url} <- labels,
        do: assert(url == Web.Endpoint.url() <> "/teams/coastrange/equipment/#{n}/checks/new")
  end

  test "labels go A to Z, ignoring case" do
    items = [item(1, "radio 2"), item(2, "AED"), item(3, "Radio 1")]

    assert [["AED", "Radio 1", "radio 2"]] =
             @team
             |> DrawStickers.sheets(items)
             |> Enum.map(fn sheet -> Enum.map(sheet, & &1.name) end)
  end
end
