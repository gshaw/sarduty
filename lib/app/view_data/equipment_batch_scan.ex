defmodule App.ViewData.EquipmentBatchScan do
  @moduledoc """
  What a barcode read or typed in a batch means (#1224). Pure of any change: it reads the
  team's items and drafts (`EquipmentItem.code_holders/3`, the rule `claim_code/3` saves
  by) and says what the phone shows. It never picks between several matches, and never
  names a draft of another batch, whose crew may not include the reader.
  """

  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentItem
  alias App.Operation.FlagEquipmentItem
  alias App.ViewData.EquipmentBatchTree

  # A barcode's and a serial number's longest, as App.ViewModel.EquipmentItemFormViewModel
  # has them.
  @longest 80

  @doc """
  What scanning `code` in `place` does: `:unreadable`, `{:open, place}` for what's
  directly in there, `{:add, code}` for a free code, or `{:conflict, conflict}`.
  """
  def read(tree, place, code) do
    case conflict(tree, place, code) do
      nil -> {:add, String.trim(code)}
      %{kind: :unreadable} -> :unreadable
      conflict -> open_or_stop(tree, place, conflict)
    end
  end

  defp open_or_stop(tree, place, conflict) do
    found = found_place(conflict)

    if found != nil and EquipmentBatchTree.parent(tree, found) == place,
      do: {:open, found},
      else: {:conflict, conflict}
  end

  defp found_place(%{item: %{d4h_equipment_id: id}}), do: {:item, id}
  defp found_place(%{draft: %{id: id}}), do: {:draft, id}
  defp found_place(_several_or_elsewhere), do: nil

  @doc """
  Why `draft`, or a new item, in `place` can't have `code`, or nil when it can. `kind` is `:unreadable`, `:many`, `:item` with the `item`, or `:draft` with
  the `draft` when it's in this batch. `flag?` is whether the item is somewhere else, so
  its location can be flagged.
  """
  def conflict(tree, place, code, draft \\ nil) do
    if unreadable?(code),
      do: conflict(:unreadable, code),
      else: held(tree, place, String.trim(code), draft)
  end

  @doc "Whether a read can't be a code: blank, too long, or not text."
  def unreadable?(code) do
    length = code |> String.trim() |> String.length()
    not String.printable?(code) or length not in 1..@longest
  end

  defp held(tree, place, code, draft) do
    case EquipmentItem.code_holders(tree.team.id, code, draft) do
      [] ->
        nil

      [%EquipmentItem{} = item] ->
        flag? = match?({:ok, _item}, FlagEquipmentItem.elsewhere(tree, place, code))
        %{conflict(:item, code) | item: item, flag?: flag?}

      [%EquipmentBatchItem{id: id}] ->
        %{conflict(:draft, code) | draft: EquipmentBatchTree.draft(tree, id)}

      _several ->
        conflict(:many, code)
    end
  end

  defp conflict(kind, code),
    do: %{kind: kind, code: String.trim(code), item: nil, draft: nil, flag?: false}
end
