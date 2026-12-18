defmodule App.Operation.ChangeEquipmentBatch do
  @moduledoc """
  The crew's changes to a batch before it's sent (#1224): moving, deleting, packing, and
  undoing a draft. `run/6` is the one way into a batch for every other change too
  (SaveEquipmentBatchItem, SaveEquipmentBatchPhoto, SaveEquipmentBatchCategories,
  FlagEquipmentItem).

  Each change is one transaction, which holds the batch (`EquipmentBatch.hold!/1`) from
  its start. Inside it the person is checked again (`EquipmentBatch.open/5`) and the batch read again, so two
  phones never save over each other, and a forged event or a login that ended does
  nothing. While a batch is sending nobody changes it; after a send that left some out,
  only a team admin does. Nothing here writes to D4H.
  """

  alias App.Adapter.FileStore
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentBatchPhoto
  alias App.Model.Team
  alias App.Operation.RunEquipmentBatch
  alias App.Repo
  alias App.ViewData.EquipmentBatchTree

  @doc """
  Runs `change` on the batch's tree (EquipmentBatchTree.load/2) as `who` for `role`,
  `:crew` or `:admin`. `change` returns `{:ok, result}` or `{:error, reason}`, which
  undoes it. `{:ok, result}` with the batch's version gone up and its open pages told, or
  `{:error, reason}`: `:gone` when `who` can't open it, `:closed` when it can't change, or
  the change's own. `error_text/1` has the words for each.
  """
  def run(%Team{} = team, who, batch_id, role, now, change) do
    result =
      Repo.transaction(fn ->
        EquipmentBatch.hold!(batch_id)

        with %EquipmentBatch{} = batch <- EquipmentBatch.open(team, who, batch_id, role, now),
             :ok <- may_change(batch, who),
             {:ok, result} <- change.(EquipmentBatchTree.load(team, batch)) do
          {bump!(batch), result}
        else
          nil -> Repo.rollback(:gone)
          {:error, reason} -> Repo.rollback(reason)
        end
      end)

    with {:ok, {batch, result}} <- result do
      EquipmentBatch.changed(batch)
      {:ok, result}
    end
  end

  defp may_change(_batch, %{viewing_as: %{}}), do: {:error, :viewing_as}
  defp may_change(%{status: :draft}, _who), do: :ok
  defp may_change(%{status: :needs_attention}, %{team_admin?: true}), do: :ok
  defp may_change(_batch, _who), do: {:error, :closed}

  defp bump!(batch),
    do:
      batch
      |> Ecto.Changeset.change([version: batch.version + 1] ++ done(batch))
      |> Repo.update!()

  # Deleting the last item a send left out leaves a batch D4H has all of.
  defp done(%{status: :needs_attention} = batch) do
    if RunEquipmentBatch.status(batch) == :sent, do: [status: :sent], else: []
  end

  defp done(_batch), do: []

  @doc "What to say for an error `run/6` returns."
  def error_text(text) when is_binary(text), do: text
  def error_text(:gone), do: "You can't open this batch now."
  def error_text(:viewing_as), do: "You're viewing as a member, so nothing is saved."
  def error_text(:closed), do: "This batch is with a team admin now, so it can't change."
  def error_text(:sending), do: "The batch is sending now."
  def error_text(:changed), do: "This item changed. Review it before you continue."
  def error_text(:batch_changed), do: "The batch changed. Review it again."
  def error_text(:deleted), do: "This item isn't in the batch now."
  def error_text(:added), do: "This item has been sent, so it can't change here."

  @doc "The draft with this id that can still change, or why it can't."
  def find_open(tree, id) do
    case EquipmentBatchTree.draft(tree, id) do
      nil -> {:error, :deleted}
      draft -> if EquipmentBatchItem.open?(draft), do: {:ok, draft}, else: {:error, :added}
    end
  end

  @doc """
  Puts a draft in another place in the batch, everything inside it with it: only its own
  parent changes.
  """
  def move(team, who, batch_id, draft_id, place, now) do
    run(team, who, batch_id, :crew, now, fn tree ->
      with {:ok, draft} <- find_open(tree, draft_id),
           :ok <- EquipmentBatchTree.takes(tree, place, draft) do
        unpack(tree, EquipmentBatchItem.place(draft))
        unpack(tree, place)
        {:ok, update!(draft, EquipmentBatchItem.place_fields(place))}
      end
    end)
  end

  @doc "Takes a draft out of the batch, frees its barcode, and deletes its photos."
  def delete(team, who, batch_id, draft_id, now) do
    run(team, who, batch_id, :crew, now, fn tree ->
      with {:ok, draft} <- find_open(tree, draft_id),
           :ok <- nothing_inside(tree, draft) do
        delete!(tree, draft)
        {:ok, draft}
      end
    end)
  end

  defp nothing_inside(tree, draft) do
    if EquipmentBatchTree.inside(tree, draft.id) == [],
      do: :ok,
      else: {:error, has_items_text(draft)}
  end

  def has_items_text(draft), do: "#{draft.title} has items inside. Move or delete them first."

  defp delete!(tree, draft) do
    unpack(tree, EquipmentBatchItem.place(draft))
    draft.photos |> Enum.flat_map(&EquipmentBatchPhoto.keys/1) |> FileStore.delete_later()
    Enum.each(draft.photos, &Repo.delete!/1)
    Repo.delete!(draft)
  end

  @doc "Marks a draft packed, or not packed again. It says nothing to D4H and stops no send."
  def pack(team, who, batch_id, draft_id, packed?, now) do
    run(team, who, batch_id, :crew, now, fn tree ->
      with {:ok, draft} <- find_open(tree, draft_id), do: {:ok, update!(draft, packed: packed?)}
    end)
  end

  @doc """
  Takes back the last item `who` added in a run of scans. Refused as `:changed` when it
  isn't their last in the run now, or anyone has changed, moved, or packed it, put
  something in it, or added a photo since.
  """
  def undo(team, who, batch_id, draft_id, now),
    do: run(team, who, batch_id, :crew, now, &take_back(&1, draft_id, who.user.id))

  defp take_back(tree, draft_id, user_id) do
    with {:ok, draft} <- find_open(tree, draft_id),
         true <- undoable?(tree, draft, user_id) do
      delete!(tree, draft)
      {:ok, draft}
    else
      false -> {:error, :changed}
      error -> error
    end
  end

  @doc "Pure. Whether `undo/5` would take the draft back for this user."
  def undoable?(tree, draft, user_id) do
    last =
      tree.drafts |> Enum.filter(&(&1.run == draft.run and &1.user_id == user_id)) |> List.last()

    draft.user_id == user_id and last != nil and last.id == draft.id and draft.version == 1 and
      EquipmentBatchTree.inside(tree, draft.id) == [] and
      Enum.all?(draft.photos, &(&1.user_id == user_id))
  end

  @doc "A changed draft: it isn't packed with new contents until someone marks it again."
  def unpack(tree, {:draft, id}) do
    case EquipmentBatchTree.draft(tree, id) do
      %{packed: true} = draft -> draft |> Ecto.Changeset.change(packed: false) |> Repo.update!()
      _open -> :ok
    end
  end

  def unpack(_tree, _place), do: :ok

  defp update!(draft, fields) do
    draft
    |> Ecto.Changeset.change(Keyword.put(fields, :version, draft.version + 1))
    |> Repo.update!()
  end
end
