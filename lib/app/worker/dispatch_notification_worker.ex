defmodule App.Worker.DispatchNotificationWorker do
  @moduledoc """
  One team's morning email of one kind for one day (#847), queued by
  ScheduleNotificationsWorker. It reads who gets it now, one per email, and queues one
  SendNotificationWorker each, in one transaction. Unique per team, kind and day in every
  state, so it runs once a day however many times it's queued. A first run after
  midnight on the team's clock sends nothing: that morning is missed, and its items stay
  on the Dashboard.
  """

  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [keys: [:team_id, :kind, :day], states: :all, period: :infinity]

  alias App.Model.Team
  alias App.Model.TeamNotification
  alias App.Notification
  alias App.Repo
  alias App.Worker.SendNotificationWorker

  @doc "Queues a dispatch from ScheduleNotificationsWorker.plan/3."
  def enqueue(%{team_id: team_id, kind: kind, day: day, start: start, finish: finish}) do
    %{
      team_id: team_id,
      kind: kind,
      day: Date.to_iso8601(day),
      start: DateTime.to_iso8601(start),
      finish: DateTime.to_iso8601(finish)
    }
    |> new()
    |> Oban.insert!()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: args, attempt: attempt}) do
    now = DateTime.utc_now()
    kind = kind(args["kind"])
    day = Date.from_iso8601!(args["day"])

    with %Team{} = team <- Repo.get(Team, args["team_id"]),
         true <- kind != nil and Notification.on?(team, kind),
         false <- attempt == 1 and late?(team, day, now) do
      queue_sends(args, TeamNotification.get_recipients(team, kind, now))
    else
      nil -> {:cancel, "the team is gone"}
      _off_or_late -> :ok
    end
  end

  defp queue_sends(args, recipients) do
    {:ok, _jobs} =
      Repo.transaction(fn -> Enum.map(recipients, &SendNotificationWorker.enqueue(args, &1)) end)

    :ok
  end

  defp late?(team, day, now) do
    today = now |> DateTime.shift_zone!(team.timezone) |> DateTime.to_date()
    Date.compare(today, day) == :gt
  end

  @doc "The kind in a job's args, or nil for one that isn't a morning kind."
  def kind("certificates"), do: :certificates
  def kind("chores"), do: :chores
  def kind(_other), do: nil
end
