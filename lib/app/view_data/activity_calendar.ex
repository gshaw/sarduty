defmodule App.ViewData.ActivityCalendar do
  @moduledoc """
  A month of a team's activities as a paper calendar (#1237): `load/3` reads them, and
  `weeks/4` puts each on its days.
  """

  import Ecto.Query

  alias App.Model.Activity
  alias App.Model.Team
  alias App.Repo
  alias Service.Convert
  alias Service.DayRange

  @full_day_seconds 24 * 60 * 60

  @doc """
  The team's activities that are on a day of `month`, its first day: those that start in
  it, and those of 24 hours or more that run into it. Drafts are in, as on Activities.
  Ones with logged time stay out (#848): D4H dates them the 1st, where they'd read as an
  event nobody went to.
  """
  def load(%Team{} = team, %Date{} = month) do
    start = DayRange.start_of_day(month, team.timezone)
    finish = month |> Date.shift(month: 1) |> DayRange.start_of_day(team.timezone)

    Activity
    |> where([a], a.team_id == ^team.id)
    |> Activity.not_deleted()
    |> where([a], a.started_at < ^finish)
    |> where([a], a.started_at >= ^start or a.finished_at > ^start)
    |> order_by([a], asc: a.started_at, asc: a.id)
    |> Repo.all()
    |> Enum.filter(&(DateTime.compare(&1.started_at, start) != :lt or full_day?(&1)))
    |> Activity.put_logged_minutes(team.id)
    |> Enum.reject(&Activity.logged?/1)
  end

  @doc """
  The weeks `month` touches, Sunday first, each 7 days of `%{date:, in_month?:, today?:,
  entries:}`. An entry is `%{activity:, first?:}`, by start: an activity under 24 hours is
  only on the day it starts, and a longer one is on each of its days. Days outside the
  month have no entries. Pure.
  """
  def weeks(activities, %Date{} = month, %Date{} = today, timezone) do
    entries = entries_by_day(activities, timezone)
    first = Date.beginning_of_week(month, :sunday)
    last = month |> Date.end_of_month() |> Date.end_of_week(:sunday)

    first
    |> Date.range(last)
    |> Enum.map(fn date ->
      in_month? = date.month == month.month

      %{
        date: date,
        in_month?: in_month?,
        today?: in_month? and date == today,
        entries: if(in_month?, do: Map.get(entries, date, []), else: [])
      }
    end)
    |> Enum.chunk_every(7)
  end

  defp entries_by_day(activities, timezone) do
    activities
    |> Enum.sort_by(&{DateTime.to_unix(&1.started_at), &1.id})
    |> Enum.flat_map(fn activity ->
      first = Convert.local_date(activity.started_at, timezone)

      for date <- Date.range(first, last_day(activity, first, timezone)),
          do: {date, %{activity: activity, first?: date == first}}
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # One that ends at midnight isn't on the day that midnight starts.
  defp last_day(activity, first, timezone) do
    if full_day?(activity),
      do: activity.finished_at |> DateTime.add(-1) |> Convert.local_date(timezone),
      else: first
  end

  defp full_day?(activity),
    do: DateTime.diff(activity.finished_at, activity.started_at) >= @full_day_seconds
end
