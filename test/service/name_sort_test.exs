defmodule Service.NameSortTest do
  use ExUnit.Case, async: true

  alias Service.NameSort

  defp sorted(names), do: Enum.sort_by(names, &NameSort.key/1)

  test "numbers sort by their value, wherever they are in the name" do
    assert sorted(["Radio 10", "Radio 2", "Radio 1", "Radio"]) ==
             ["Radio", "Radio 1", "Radio 2", "Radio 10"]

    assert sorted(["Rope 100 m (2)", "Rope 60 m (11)", "Rope 60 m (2)"]) ==
             ["Rope 60 m (2)", "Rope 60 m (11)", "Rope 100 m (2)"]

    assert sorted(["Anchor", "12 m ladder", "02 DRAWER #1"]) ==
             ["02 DRAWER #1", "12 m ladder", "Anchor"]
  end

  test "case doesn't count, and a missing name goes first" do
    assert sorted(["Training room", "copper ridge lower", "Copper Ridge", nil]) ==
             [nil, "Copper Ridge", "copper ridge lower", "Training room"]
  end

  test "two records with one title go by id" do
    records = [%{id: 2, title: "Radio 2"}, %{id: 3, title: "radio 1"}, %{id: 1, title: "Radio 2"}]
    assert records |> NameSort.by_title() |> Enum.map(& &1.id) == [3, 1, 2]
  end
end
