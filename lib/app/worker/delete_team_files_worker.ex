defmodule App.Worker.DeleteTeamFilesWorker do
  @moduledoc """
  Deletes a deleted team's files from the file store (#1032): everything under its
  prefix, such as its activities' photos and its form drafts' PDFs. Queued in the
  transaction that deletes its rows (App.Operation.DeleteTeam), so a store that refuses
  is tried again. A team restored since keeps what it has: its restore left out the rows
  that named the old files.
  """

  use Oban.Worker, queue: :default, max_attempts: 10

  alias App.Adapter.FileStore
  alias App.Model.Team
  alias App.Repo

  @doc "Queues the delete, in the transaction that deletes the team's rows."
  def enqueue(%Team{id: id}), do: %{team_id: id} |> new() |> Oban.insert!()

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"team_id" => id}}) do
    cond do
      Repo.get(Team, id) -> {:cancel, "the team is back"}
      not FileStore.available?() -> {:cancel, "no file store"}
      true -> FileStore.delete_all(:teams, id)
    end
  end
end
