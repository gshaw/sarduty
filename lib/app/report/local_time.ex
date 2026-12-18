defmodule App.Report.LocalTime do
  @moduledoc """
  A stored UTC time as the team's local time, in SQL. Postgres has its own copy of the
  time zones, and App.Report.LocalTimeTest checks that it agrees with tzdata's: British
  Columbia stopped changing its clocks in November 2026, so an old copy is an hour out.
  """

  @doc """
  `column`, a UTC time, as the time on the clock in `timezone`:
  `["(", local(column, timezone), ")::date"]` is the local day.
  """
  def local(column, timezone),
    do: ["(", column, " AT TIME ZONE 'UTC' AT TIME ZONE ", zone(timezone), ")"]

  @doc """
  The start of a day in `timezone` as a UTC time, as a stored time is: `day` is SQL for a
  date. A D4H date field holds a day, not a moment, so it reads as the day it says, never
  the day before.
  """
  def day_start(day, timezone),
    do: ["((", day, ")::timestamp AT TIME ZONE ", zone(timezone), " AT TIME ZONE 'UTC')"]

  defp zone(timezone), do: ["'", String.replace(timezone, "'", "''"), "'"]
end
