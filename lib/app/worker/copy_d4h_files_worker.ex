defmodule App.Worker.CopyD4HFilesWorker do
  @moduledoc """
  Copies a team's files from D4H into Files (App.Operation.CopyD4HFiles), after each
  full refresh, so the refresh neither waits for it nor fails with it (#1184 R53). A
  file that didn't come is tried at the next full refresh, which is its retry.
  """

  # One per team waiting or running: a second would find the same files. Its own queue
  # of 1, so one file is held in memory at a time and a long first copy never holds up
  # a team's refresh.
  use Oban.Worker,
    queue: :files,
    max_attempts: 2,
    unique: [keys: [:team_id], states: [:available, :scheduled, :executing], period: :infinity]

  alias App.Model.Team
  alias App.Operation.CopyD4HFiles

  @doc "Queues the team's copy, unless one is already waiting or running."
  def enqueue(%Team{id: id}), do: %{team_id: id} |> new() |> Oban.insert()

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"team_id" => team_id}}) do
    {:ok, _counts} = CopyD4HFiles.call(team_id)
    :ok
  end
end
