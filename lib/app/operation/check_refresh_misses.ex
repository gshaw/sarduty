defmodule App.Operation.CheckRefreshMisses do
  @moduledoc """
  Watches what a nightly refresh found the syncs missed (#1182, R3). Each refresh keeps
  its counts on its `d4h_team_refresh` event, by table. A table's normal is its highest
  count over the team's last 30 nights, so a team whose refresh always rewrites many rows
  stays quiet, and a night over it sends a Honeybadger notice: a sync that starts
  missing rows otherwise fails without a sound. A table gets a normal after 7 nights, so
  a new team, or a table counted for the first time, says nothing until then.
  """

  import Ecto.Query

  alias App.Model.Event
  alias App.Repo

  @days 30
  @nights 7

  @doc """
  Sends a notice when tonight's `missed` is over a table's normal, from the team's
  refreshes before `now`. Returns what was over, `[]` when nothing was.
  """
  def call(team_id, missed, now) do
    case over_normal(missed, team_id |> history(now) |> nights(now)) do
      [] ->
        []

      over ->
        Honeybadger.notify(
          %RuntimeError{message: "A full refresh found more than the syncs usually miss"},
          metadata: %{team_id: team_id, over: Map.new(over, &{&1.table, Map.delete(&1, :table)})},
          fingerprint: "refresh-missed-#{team_id}"
        )

        over
    end
  end

  @doc """
  Pure. Each table in `missed` whose count is over its normal: the highest count for it
  in `history`, a list of earlier nights' counts by table name, once at least #{@nights}
  nights have it. Each is `%{table, count, normal}`.
  """
  def over_normal(missed, history) do
    missed
    |> Enum.map(fn {table, count} -> {to_string(table), count} end)
    |> Enum.sort()
    |> Enum.flat_map(&over(&1, history))
  end

  defp over({table, count}, history) do
    past = for night <- history, is_integer(night[table]), do: night[table]

    if length(past) >= @nights and count > Enum.max(past),
      do: [%{table: table, count: count, normal: Enum.max(past)}],
      else: []
  end

  @doc """
  Pure. Refreshes, as `{occurred_at, counts}`, by night: each table's highest count of
  the refreshes in it. A night runs from 06:00 UTC, when the nightly refreshes start, so
  a refresh a team admin starts by hand adds no night of its own. Only the #{@days}
  nights before the night of `now` count: tonight isn't over, and it's the one being
  weighed.
  """
  def nights(refreshes, now) do
    counted = counted_nights(now)

    refreshes
    |> Enum.group_by(fn {at, _counts} -> night(at) end)
    |> Enum.filter(fn {night, _runs} -> night in counted end)
    |> Enum.map(fn {_night, runs} ->
      runs
      |> Enum.map(&elem(&1, 1))
      |> Enum.reduce(&Map.merge(&1, &2, fn _k, a, b -> max(a, b) end))
    end)
  end

  defp counted_nights(now) do
    tonight = night(now)
    tonight |> Date.add(-@days) |> Date.range(Date.add(tonight, -1))
  end

  defp night(at), do: at |> DateTime.add(-6, :hour) |> DateTime.to_date()

  defp history(team_id, now) do
    # A day more than the nights, so the oldest night's early runs are in; nights/2 cuts.
    since = DateTime.add(now, -(@days + 1), :day)

    Event
    |> where([e], e.kind == :d4h_team_refresh and e.team_id == ^team_id)
    |> where([e], e.occurred_at >= ^since)
    |> select([e], {e.occurred_at, e.data})
    |> Repo.all()
    |> Enum.filter(fn {_at, data} -> data["outcome"] == "ok" and is_map(data["missed"]) end)
    |> Enum.map(fn {at, data} -> {at, data["missed"]} end)
  end
end
