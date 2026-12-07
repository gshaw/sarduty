defmodule App.Worker.DeleteTeamFilesWorker do
  @moduledoc """
  Deletes a deleted team's files from the file store (#1032): everything under its
  prefix, such as its activities' photos and its form drafts' PDFs. Queued in the
  transaction that deletes its rows (App.Operation.DeleteTeam), for when its snapshot
  is no longer kept, and tried again when the store refuses. It deletes the snapshot
  first, so no restore can bring back rows whose files are gone. A team restored before
  then keeps its files. Deleting it again cancels this job with the team's others and
  queues a new one.
  """

  use Oban.Worker, queue: :default, max_attempts: 10

  alias App.Adapter.FileStore
  alias App.Model.Team
  alias App.Operation.DeleteTeam
  alias App.Repo

  @doc """
  Queues the delete, in the transaction that deletes the team's rows: for when
  `snapshot`, the copy's path, is no longer kept, or at once for nil.
  """
  def enqueue(%Team{id: id}, snapshot) do
    days = if snapshot, do: DeleteTeam.snapshot_days(), else: 0

    %{team_id: id, snapshot: snapshot}
    |> new(schedule_in: days * 86_400)
    |> Oban.insert!()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"team_id" => id} = args}) do
    with :ok <- delete_snapshot(args["snapshot"]) do
      cond do
        back?(id) -> {:cancel, "the team is back"}
        not FileStore.available?() -> {:cancel, "no file store"}
        true -> FileStore.delete_all(:teams, id)
      end
    end
  end

  # Under the write lock, after the snapshot is gone: a restore that attached it before
  # has committed by then, and one that has not finds no copy (App.Operation.RestoreTeam).
  defp back?(id) do
    {:ok, back?} = Repo.transaction(fn -> Repo.get(Team, id) != nil end)
    back?
  end

  defp delete_snapshot(nil), do: :ok

  defp delete_snapshot(path) do
    case File.rm_rf(path) do
      {:ok, _removed} -> :ok
      {:error, reason, _path} -> {:error, reason}
    end
  end
end
