defmodule App.Operation.RetryBatchPhoto do
  @moduledoc """
  Sends one photo of an added item again (#1224), without ever making a second item or a
  second photo. D4H's files on the item are read first: one with the photo's title is the
  photo, so it's done; with none, it's sent once; with more than one, or when D4H can't
  be read, nothing is sent and it stays as it was, with the reason.
  """

  alias App.Adapter.D4H
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchItem
  alias App.Model.Team
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.RunEquipmentBatch
  alias App.Operation.SendBatchStep
  alias App.Repo
  alias App.ViewData.EquipmentBatchTree

  @doc """
  Starts it: `{:ok, photo}` once it's claimed, or `{:error, reason}` for
  ChangeEquipmentBatch.error_text/1.
  """
  def call(team, who, %EquipmentBatch{} = batch, photo_id, now) do
    RunEquipmentBatch.start(
      batch,
      fn -> claim(team, who, batch, photo_id, now) end,
      fn photo ->
        team = Repo.get!(Team, team.id)
        item = Repo.get!(EquipmentBatchItem, photo.equipment_batch_item_id)
        retry(team, who.user, Repo.preload(item, :photos), photo)
        RunEquipmentBatch.finish!(batch)
      end
    )
  end

  defp claim(team, who, batch, photo_id, now) do
    ChangeEquipmentBatch.run(team, who, batch.id, :admin, now, fn tree ->
      photo = tree |> EquipmentBatchTree.photos() |> Enum.find(&(&1.id == photo_id))

      if photo && photo.outcome != :added && photo.state == :ready && added?(tree, photo),
        do: {:ok, photo |> Ecto.Changeset.change(outcome: :sending) |> Repo.update!()},
        else: {:error, "This photo went through already."}
    end)
  end

  defp added?(tree, photo),
    do: EquipmentBatchTree.draft(tree, photo.equipment_batch_item_id).outcome == :added

  defp retry(team, user, item, %{id: id} = photo) do
    {_photo, title, profile?} =
      item
      |> SendBatchStep.photos()
      |> Enum.find(fn {found, _title, _profile?} -> found.id == id end)

    case already(team, item, title) do
      :none -> SendBatchStep.send_photo(team, user, photo, item.d4h_id, title, profile?)
      {:ok, document} -> added!(photo, document)
      {:error, text} -> RunEquipmentBatch.record!(photo, {:unknown, text})
    end
  end

  defp already(team, item, title) do
    with {:ok, documents} <- documents(team, item) do
      case Enum.filter(documents, &(&1.title == title)) do
        [] -> :none
        [document] -> {:ok, document}
        _several -> {:error, "#{D4H.service_name(team)} has more than 1 photo with this name."}
      end
    end
  end

  defp added!(photo, document),
    do: RunEquipmentBatch.record!(photo, {:added, nil, document.d4h_document_id})

  defp documents(team, item) do
    {:ok,
     team |> D4H.build_context_from_team() |> D4H.fetch_equipment_item_documents(item.d4h_id)}
  rescue
    error in [D4H.Error, Req.TransportError] -> {:error, D4H.error_text(team, error)}
  end
end
