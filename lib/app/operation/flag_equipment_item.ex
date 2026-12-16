defmodule App.Operation.FlagEquipmentItem do
  @moduledoc """
  Notes that an item the team has was found somewhere other than where the copy has it,
  while a crew records a batch (#1224). It changes nothing and is never sent: a team admin
  moves the item in D4H. Both places are kept in words, as they were then.
  """

  alias App.Model.EquipmentBatchFlag
  alias App.Model.EquipmentItem
  alias App.Operation.ChangeEquipmentBatch
  alias App.Repo
  alias App.ViewData.EquipmentBatchTree
  alias App.ViewData.EquipmentList

  @doc """
  Flags the one item with barcode `code` as found in `place`. `:changed` when the code
  isn't exactly one item's now, or the copy has it there.
  """
  def call(team, who, batch_id, place, code, now) do
    ChangeEquipmentBatch.run(team, who, batch_id, :crew, now, fn tree ->
      with {:ok, item} <- elsewhere(tree, place, code),
           do: {:ok, insert!(tree, place, item, who, now)}
    end)
  end

  @doc """
  The one item `code` names that the copy has somewhere other than `place`, or
  `{:error, :changed}`: none, more than one, a draft, or one that's there already.
  """
  def elsewhere(tree, place, code) do
    with [%EquipmentItem{} = item] <- EquipmentItem.code_holders(tree.team.id, code),
         true <- EquipmentBatchTree.place?(tree, place),
         false <- here?(tree, place, item) do
      {:ok, item}
    else
      _other -> {:error, :changed}
    end
  end

  defp here?(tree, place, item),
    do:
      EquipmentBatchTree.parent(tree, {:item, item.d4h_equipment_id}) == place or
        match?(%{start_item: %{id: id}} when id == item.id, tree)

  defp insert!(tree, place, item, who, now) do
    found_place = EquipmentBatchTree.path_text(tree, place)

    Repo.insert!(
      %EquipmentBatchFlag{
        team_id: tree.team.id,
        equipment_batch_id: tree.batch.id,
        user_id: who.user.id,
        d4h_equipment_id: item.d4h_equipment_id,
        title: item.title,
        code: item.barcode,
        recorded_place: EquipmentList.where_of(item),
        found_place: found_place,
        inserted_at: now,
        updated_at: now
      },
      on_conflict: [set: [found_place: found_place, user_id: who.user.id, updated_at: now]],
      conflict_target: [:equipment_batch_id, :d4h_equipment_id]
    )
  end
end
