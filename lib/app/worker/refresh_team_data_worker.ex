defmodule App.Worker.RefreshTeamDataWorker do
  # One per team waiting or running: the running one fetches everything a second would.
  # A failed one waiting to retry doesn't block a new one.
  use Oban.Worker,
    queue: :refresh,
    max_attempts: 3,
    unique: [keys: [:team_id], states: [:available, :scheduled, :executing], period: :infinity]

  import Ecto.Query

  alias App.Adapter.D4H
  alias App.Model.Event
  alias App.Model.Team
  alias App.Operation.CheckMemberPhoto
  alias App.Operation.CheckRefreshMisses
  alias App.Operation.CopyD4HFiles
  alias App.Operation.IssueEveryMemberCard
  alias App.Operation.RefreshD4HData
  alias App.Operation.SyncD4HChanges
  alias App.Repo
  alias App.Worker.CopyD4HFilesWorker
  alias App.Worker.PushPassUpdatesWorker
  alias App.Worker.SyncTeamChangesWorker

  @doc "Queues a full refresh of the team, unless one is already waiting or running."
  def enqueue(%Team{id: id}), do: %{team_id: id} |> new() |> Oban.insert()

  # Retry a failed refresh after 15, then 30 minutes, rather than waiting a day.
  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: attempt * 15 * 60

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"team_id" => team_id}}) do
    team = Team.get!(team_id)
    started_at = DateTime.utc_now()
    {:ok, team} = Team.update(team, %{d4h_refresh_result: "Refreshing"})
    Team.refreshed(team)

    # Marked Refreshing first, so no new sync starts. A sync's writes would count as rows
    # the syncs missed, so the refresh waits for a running one to finish.
    if syncing?(team), do: {:snooze, 5}, else: refresh(team, started_at)
  end

  defp syncing?(team) do
    Oban.Job
    |> where([j], j.worker == ^inspect(SyncTeamChangesWorker) and j.state == "executing")
    |> where([j], fragment("? @> ?", j.args, type(^%{team_id: team.id}, :map)))
    |> Repo.exists?()
  end

  defp refresh(team, started_at) do
    team |> RefreshD4HData.call() |> finish(team, started_at)
  rescue
    e ->
      record(team, started_at, %{outcome: "failed", error: e |> Exception.message() |> short()})

      {:ok, team} = Team.update(team, %{d4h_refresh_result: "Error: #{refresh_error(team, e)}"})
      Team.refreshed(team)
      # Reraise so the job fails with the real exception and stacktrace, which
      # App.Worker.ErrorReporter sends to Honeybadger.
      reraise e, __STACKTRACE__
  end

  defp finish({:ok, team, missed}, _team, started_at) do
    CheckRefreshMisses.call(team.id, missed, DateTime.utc_now())
    record(team, started_at, %{outcome: "ok", missed: missed})
    {:ok, team} = Team.update(team, %{d4h_refresh_result: "OK"})
    Team.refreshed(team)
    Team.synced(team.id, SyncD4HChanges.lists())
    PushPassUpdatesWorker.enqueue(team)
    # New photos are found here, nightly, so the switch's cards go to them (#1012).
    CheckMemberPhoto.check_team(team, DateTime.utc_now())
    IssueEveryMemberCard.call(team, DateTime.utc_now())
    # After the refresh, so a new record's files have it to go on (#1184 R53).
    if CopyD4HFiles.copies?(team), do: CopyD4HFilesWorker.enqueue(team)
    :ok
  end

  # Only a person can fix a missing or rejected key, so a cancelled job is neither
  # retried nor sent to Honeybadger.
  defp finish({:error, reason}, team, started_at) do
    message = RefreshD4HData.error_message(team, reason)
    record(team, started_at, %{outcome: "key_error", error: message})
    {:ok, team} = Team.update(team, %{d4h_refresh_result: "Error: #{message}"})
    Team.refreshed(team)
    {:cancel, message}
  end

  # A failed request names who refused or did not answer. Anything else is SAR Duty's own.
  defp refresh_error(team, %D4H.Error{} = error), do: D4H.error_text(team, error)
  defp refresh_error(team, %Req.TransportError{} = error), do: D4H.error_text(team, error)
  defp refresh_error(_team, error), do: Exception.message(error)

  # One event per attempt, so a retried team shows each failure.
  defp record(team, started_at, data) do
    now = DateTime.utc_now()

    Event.record!(:d4h_team_refresh,
      team_id: team.id,
      duration_ms: Event.duration_ms(started_at, now),
      data: data,
      occurred_at: now
    )
  end

  defp short(message), do: String.slice(message, 0, 500)
end
