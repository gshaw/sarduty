defmodule App.ViewData.EquipmentBatchCategoryRows do
  @moduledoc """
  Choose categories' rows (#1224): an equipment batch's drafts, those added one after
  another in a run together while they share a category, so 4 radios are one choice. One
  given another category on its own page leaves its run's row. Pure.
  """

  alias App.Model.EquipmentBatchItem
  alias App.ViewData.EquipmentBatchTree
  alias App.ViewModel.EquipmentBatchItemFormViewModel
  alias App.ViewModel.EquipmentItemFormViewModel

  @doc """
  `[%{key:, title:, value:, drafts:}]` in the batch's order, `key` the first draft's id
  and `value` the category as the item form has it. Only drafts that can still change.
  """
  def rows(tree) do
    drafts =
      for %{draft: draft} <- EquipmentBatchTree.walk(tree),
          EquipmentBatchItem.open?(draft),
          do: draft

    drafts
    |> Enum.group_by(&group(&1))
    |> Map.values()
    |> Enum.sort_by(fn [first | _rest] -> Enum.find_index(drafts, &(&1.id == first.id)) end)
    |> Enum.map(fn [first | _rest] = drafts ->
      %{key: first.id, title: title(drafts), value: value(first), drafts: drafts}
    end)
  end

  defp group(draft), do: {draft.run, value(draft)}
  defp value(draft), do: EquipmentBatchItemFormViewModel.category_value(draft)

  # "Radio 5 to Radio 8" only when each name counts on from the one before, so a name that
  # isn't in between never reads as if it is.
  defp title([draft]), do: draft.title

  defp title(drafts) do
    names = Enum.map(drafts, & &1.title)

    counted? =
      names
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.all?(fn [a, b] -> a != b and EquipmentItemFormViewModel.next_title(a) == b end)

    if counted? and length(names) > 2,
      do: "#{List.first(names)} to #{List.last(names)}",
      else: Enum.join(names, ", ")
  end
end
