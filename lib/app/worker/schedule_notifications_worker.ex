defmodule App.Worker.ScheduleNotificationsWorker do
  @moduledoc """
  The morning emails (#847). Every hour it queues, for each team where it is 07:00 or
  later today on its clock, one DispatchNotificationWorker per morning kind its team has
  on and hasn't set to Nobody, for that day. The dispatch is unique per team, kind and
  day, so the later runs that day add nothing, and a run missed over a deploy heals
  with the next one, until midnight on the team's clock. Try a demo teams get none.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  import Ecto.Query

  alias App.Model.Team
  alias App.Model.TeamNotification
  alias App.Notification
  alias App.Repo
  alias App.Worker.DispatchNotificationWorker

  # In microseconds, as chores and certificates keep their times, so a query can take it.
  @hour ~T[07:00:00.000000]

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    now = DateTime.utc_now()

    for dispatch <- plan(Team.get_all_real(), not_nobody(), now) do
      DispatchNotificationWorker.enqueue(dispatch)
    end

    :ok
  end

  # `{team_id, kind}` for each morning kind saved as anything but Nobody.
  defp not_nobody do
    TeamNotification
    |> where([n], n.kind in [:certificates, :chores] and n.who != :nobody)
    |> select([n], {n.team_id, n.kind})
    |> Repo.all()
    |> MapSet.new()
  end

  @doc """
  Pure. The dispatches due at `now` for `teams`, given `saved`, the `{team_id, kind}`
  saved as anything but Nobody: `%{team_id:, kind:, day:, start:, finish:}` for each team
  whose clock reads 07:00 or later, each morning kind it has on and in `saved`. `day` is
  the team's date, and the window runs from 07:00 the day before to 07:00 that day on its
  clock, in UTC.
  """
  def plan(teams, saved, now), do: Enum.flat_map(teams, &plan_team(&1, saved, now))

  defp plan_team(team, saved, now) do
    local = DateTime.shift_zone!(now, team.timezone)

    if local |> DateTime.to_time() |> Time.compare(@hour) == :lt do
      []
    else
      day = DateTime.to_date(local)
      {start, finish} = window(day, team.timezone)

      for kind <- Notification.kinds(team),
          Notification.timing(kind) == :morning,
          MapSet.member?(saved, {team.id, kind}),
          do: %{team_id: team.id, kind: kind, day: day, start: start, finish: finish}
    end
  end

  @doc "Pure. 07:00 the day before `day` to 07:00 on `day`, on `timezone`'s clock, in UTC."
  def window(%Date{} = day, timezone),
    do: {at_seven(Date.add(day, -1), timezone), at_seven(day, timezone)}

  defp at_seven(day, timezone) do
    at =
      case DateTime.new(day, @hour, timezone) do
        {:ok, at} -> at
        {:ambiguous, first, _second} -> first
        {:gap, _before, after_gap} -> after_gap
      end

    DateTime.shift_zone!(at, "Etc/UTC")
  end
end
