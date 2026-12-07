defmodule App.Worker.DeleteTeamFilesWorker do
  @moduledoc """
  Deletes a deleted team's files from the file store (#1032): everything under its
  prefix, such as its activities' photos and its form drafts' PDFs. Queued in the
  transaction that deletes its rows (App.Operation.DeleteTeam), to run once the team
  can no longer be restored, and tried again when the store refuses. A team restored
  before then keeps its files. Deleting it again cancels this job with the team's
  others and queues a new one.
  """

  use Oban.Worker, queue: :default, max_attempts: 10

  alias App.Adapter.FileStore
  alias App.Model.Team
  alias App.Repo

  @doc """
  Queues the delete, in the transaction that deletes the team's rows: in `days`, as
  long as its snapshot is kept, or at once for nil.
  """
  def enqueue(%Team{id: id}, days) do
    %{team_id: id} |> new(schedule_in: (days || 0) * 86_400) |> Oban.insert!()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"team_id" => id}}) do
    cond do
      Repo.get(Team, id) -> {:cancel, "the team is back"}
      not FileStore.available?() -> {:cancel, "no file store"}
      true -> FileStore.delete_all(:teams, id)
    end
  end
end
