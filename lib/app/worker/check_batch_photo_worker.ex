defmodule App.Worker.CheckBatchPhotoWorker do
  @moduledoc """
  Looks for the virus check's answer on a new photo in an equipment batch
  (App.Operation.CheckBatchPhoto, #1224), and looks again later until there is one, as
  App.Worker.CheckFileWorker does for a file on a record.
  """

  use Oban.Worker,
    queue: :default,
    max_attempts: 5,
    unique: [keys: [:photo_id], states: [:available, :scheduled, :executing], period: :infinity]

  alias App.Model.EquipmentBatchPhoto
  alias App.Operation.CheckBatchPhoto

  @doc "Queues the first look at `photo`, a few seconds after it was stored at `now`."
  def enqueue(%EquipmentBatchPhoto{id: id}, %DateTime{} = now) do
    %{photo_id: id, since: DateTime.to_iso8601(now)} |> new(schedule_in: 4) |> Oban.insert!()
    :ok
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"photo_id" => id, "since" => since}}) do
    {:ok, since, _offset} = DateTime.from_iso8601(since)

    case CheckBatchPhoto.call(id, since, DateTime.utc_now()) do
      :ok -> :ok
      {:waiting, seconds} -> {:snooze, seconds}
    end
  end
end
