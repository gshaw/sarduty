defmodule App.Operation.SaveEquipmentBatchPhoto do
  @moduledoc """
  Photos of a draft in an equipment batch (#1224). They wait in the file store, whether
  or not the team has Files, since they're on their way to D4H: with no store there are
  no photos. `prepare/2` makes what's kept from an upload, a JPEG with no location or
  camera data, as a photo on a record is (Service.RecordFile). Each is stored before the
  transaction that adds its row, and taken out again if that fails, so a file is never
  left with no row and a photo in place is never lost to one that didn't store.
  """

  alias App.Adapter.FileStore
  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentBatchPhoto
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.CheckBatchPhoto
  alias App.Repo
  alias App.ViewData.EquipmentBatchTree

  @doc "`{:ok, %{files:, thumb:}}`, or `{:error, text}` for a file that isn't a photo."
  def prepare(bytes, name) do
    if Service.MemberFile.type(bytes) in [:image, :heic] do
      with {:ok, %{kind: :photo, files: files}} <- Service.RecordFile.prepare(bytes, name),
           {:ok, thumb} <- Service.Image.jpeg(files.tile, 160),
           do: {:ok, %{files: files, thumb: Base.encode64(thumb)}}
    else
      {:error, "Select a photo."}
    end
  end

  @doc "Adds a photo after the draft's others."
  def add(team, who, batch_id, draft_id, prepared, now) do
    with_stored(team, [prepared], fn [token] ->
      ChangeEquipmentBatch.run(
        team,
        who,
        batch_id,
        :crew,
        now,
        &add_to(&1, draft_id, token, who, now)
      )
    end)
  end

  defp add_to(tree, draft_id, token, who, now) do
    with {:ok, draft} <- ChangeEquipmentBatch.find_open(tree, draft_id),
         do: {:ok, insert!(draft, token, next_position(draft), who, now)}
  end

  @doc "Puts a photo in place of one of the draft's, and deletes that one."
  def replace(team, who, batch_id, photo_id, prepared, now) do
    with_stored(team, [prepared], fn [token] ->
      ChangeEquipmentBatch.run(
        team,
        who,
        batch_id,
        :crew,
        now,
        &put_in_place(&1, photo_id, token, who, now)
      )
    end)
  end

  defp put_in_place(tree, photo_id, token, who, now) do
    with %EquipmentBatchPhoto{} = old <- find_photo(tree, photo_id),
         {:ok, draft} <- ChangeEquipmentBatch.find_open(tree, old.equipment_batch_item_id) do
      if old.state != :refused, do: old |> EquipmentBatchPhoto.keys() |> FileStore.delete_later()
      Repo.delete!(old)
      {:ok, insert!(draft, token, old.position, who, now)}
    else
      nil -> {:error, :deleted}
      error -> error
    end
  end

  defp find_photo(tree, id), do: tree |> EquipmentBatchTree.photos() |> Enum.find(&(&1.id == id))

  defp next_position(%EquipmentBatchItem{photos: photos}),
    do: (photos |> Enum.map(& &1.position) |> Enum.max(fn -> 0 end)) + 1

  @doc "A stored photo's row, and its virus check, inside a transaction."
  def insert!(%EquipmentBatchItem{} = draft, token, position, who, now) do
    photo =
      Repo.insert!(%EquipmentBatchPhoto{
        team_id: draft.team_id,
        equipment_batch_id: draft.equipment_batch_id,
        equipment_batch_item_id: draft.id,
        user_id: who.user.id,
        file_token: token,
        position: position,
        state: if(FileStore.checks_viruses?(), do: :checking, else: :ready),
        inserted_at: now,
        updated_at: now
      })

    CheckBatchPhoto.start(photo, now)
    photo
  end

  @doc """
  Stores each prepared photo and calls `save` with their tokens, in order. Anything but
  `{:ok, _}` from it, or a photo the store refused, takes them all out again.
  """
  def with_stored(team, prepared, save) do
    tokens = Enum.map(prepared, fn _photo -> FileStore.new_token() end)

    stored? =
      prepared
      |> Enum.zip(tokens)
      |> Enum.all?(fn {photo, token} -> store(team, token, photo.files) end)

    result =
      if stored?,
        do: save.(tokens),
        else: {:error, "SAR Duty could not keep the photo. Try again."}

    if !match?({:ok, _saved}, result), do: discard(team, tokens)
    result
  end

  defp store(team, token, files) do
    Enum.all?(files, fn {variant, bytes} ->
      team |> key(token, variant) |> FileStore.put(bytes, "image/jpeg") == :ok
    end)
  end

  defp discard(_team, []), do: :ok

  defp discard(team, tokens) do
    FileStore.delete_later(
      for token <- tokens,
          variant <- EquipmentBatchPhoto.variants(),
          do: key(team, token, variant)
    )
  end

  defp key(team, token, variant),
    do:
      EquipmentBatchPhoto.key(%EquipmentBatchPhoto{team_id: team.id, file_token: token}, variant)
end
