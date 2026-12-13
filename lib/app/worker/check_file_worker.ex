defmodule App.Worker.CheckFileWorker do
  @moduledoc """
  Looks for the virus check's answer on a new file (App.Operation.CheckFile, #1184 Part
  2), and looks again later until there is one. CheckFile gives up an hour after
  `since`, so the job ends by then.
  """

  use Oban.Worker,
    queue: :default,
    max_attempts: 5,
    unique: [keys: [:file_id], states: [:available, :scheduled, :executing], period: :infinity]

  alias App.Model.RecordFile
  alias App.Operation.CheckFile

  @doc "Queues the first look at `file`, a few seconds after it was stored at `now`."
  def enqueue(%RecordFile{id: id}, %DateTime{} = now) do
    %{file_id: id, since: DateTime.to_iso8601(now)} |> new(schedule_in: 10) |> Oban.insert!()
    :ok
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"file_id" => id, "since" => since}}) do
    {:ok, since, _offset} = DateTime.from_iso8601(since)

    case CheckFile.call(id, since, DateTime.utc_now()) do
      :ok -> :ok
      {:waiting, seconds} -> {:snooze, seconds}
    end
  end
end
