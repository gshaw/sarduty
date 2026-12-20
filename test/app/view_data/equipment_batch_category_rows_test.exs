defmodule App.ViewData.EquipmentBatchCategoryRowsTest do
  use App.DataCase, async: true

  import App.EquipmentBatchFixtures

  alias App.ViewData.EquipmentBatchCategoryRows

  setup do
    context = batch_team_fixture()
    Map.put(context, :batch, batch_fixture(context))
  end

  defp add(context, title, category, opts \\ []) do
    params = %{"title" => title, "category" => category}
    draft_fixture(context.team, context.crew, context.batch, :start, params, opts)
  end

  defp rows(context), do: context.team |> tree(context.batch) |> EquipmentBatchCategoryRows.rows()

  defp titles(context),
    do: context |> rows() |> Enum.map(&{&1.title, &1.value, length(&1.drafts)})

  test "a run is one row while it shares a category, and an exception leaves it", context do
    five = add(context, "Radio 5", "kind:1")
    for n <- 6..8, do: add(context, "Radio #{n}", "kind:1", like: five.id)
    odd = add(context, "Radio 9", "kind:2", like: five.id)
    other = add(context, "Saw", "kind:1")

    assert titles(context) == [
             {"Radio 5 to Radio 8", "kind:1", 4},
             {"Radio 9", "kind:2", 1},
             {"Saw", "kind:1", 1}
           ]

    assert context |> rows() |> Enum.map(& &1.key) == [five.id, odd.id, other.id]
  end

  test "a gap, a repeat, or a pair is named in full", context do
    five = add(context, "Radio 5", "")
    for title <- ["Radio 6", "Radio 8"], do: add(context, title, "", like: five.id)
    rope = add(context, "Rope", "")
    add(context, "Rope", "", like: rope.id)
    assert titles(context) == [{"Radio 5, Radio 6, Radio 8", "", 3}, {"Rope, Rope", "", 2}]
  end

  test "one D4H has already isn't there to change", context do
    saw = add(context, "Saw", "kind:1")
    saw |> Ecto.Changeset.change(outcome: :added, d4h_id: 9) |> Repo.update!()
    assert rows(context) == []
  end
end
