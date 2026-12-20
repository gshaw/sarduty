defmodule App.Operation.CheckBatchPhoto do
  @moduledoc """
  Reads the virus check's answer for a photo in an equipment batch (#1224), by the rule
  files on records have (App.Operation.CheckFile.look/4). Clean, the crew sees it and it
  can go to D4H. Refused, its file is deleted and the photo stays on its draft as
  `:refused`, so the draft's page asks for another.
  """

  import Ecto.Query

  alias App.Adapter.FileStore
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchPhoto
  alias App.Operation.CheckFile
  alias App.Repo
  alias App.Worker.CheckBatchPhotoWorker

  @doc "`:ok` once it's settled, or gone, or `{:waiting, seconds}` until the next look."
  def call(photo_id, %DateTime{} = since, %DateTime{} = now) do
    case Repo.get(EquipmentBatchPhoto, photo_id) do
      %EquipmentBatchPhoto{state: :checking} = photo ->
        metadata = %{batch_photo_id: photo.id, team_id: photo.team_id}

        case photo |> EquipmentBatchPhoto.keys() |> CheckFile.look(since, now, metadata) do
          {:waiting, seconds} -> {:waiting, seconds}
          :clean -> settle(photo, :ready)
          _refused -> settle(photo, :refused)
        end

      _gone_or_settled ->
        :ok
    end
  end

  defp settle(photo, state) do
    {:ok, _} =
      Repo.transaction(fn ->
        {count, _} =
          EquipmentBatchPhoto
          |> where([p], p.id == ^photo.id and p.state == :checking)
          |> Repo.update_all(set: [state: state])

        if count > 0 and state == :refused,
          do: photo |> EquipmentBatchPhoto.keys() |> FileStore.delete_later()
      end)

    EquipmentBatch |> Repo.get!(photo.equipment_batch_id) |> EquipmentBatch.changed()
    :ok
  end

  @doc "Queues the check of a photo just inserted `:checking`, in the insert's transaction."
  def start(%EquipmentBatchPhoto{state: :checking} = photo, now),
    do: CheckBatchPhotoWorker.enqueue(photo, now)

  def start(%EquipmentBatchPhoto{}, _now), do: :ok
end
