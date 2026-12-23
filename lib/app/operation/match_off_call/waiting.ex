defmodule App.Operation.MatchOffCall.Waiting do
  @moduledoc """
  What D4H does not have yet, for the pages to say (R52 of #1267). Pure, and worked out
  from what D4H had last time, so a page asks D4H nothing.
  """

  alias App.Model.Member
  alias App.Model.OffCallTime
  alias App.Model.OnCall
  alias App.Model.Team
  alias App.Operation.MatchOffCall.Plan
  alias Service.Spans

  @doc """
  - `times` and `periods` are the ids of the times and away periods with hours D4H is
    missing.
  - `still` is hours only D4H has, as `%{starts_at:, ends_at:}`: a time ended or deleted
    here that D4H still has.
  """
  defstruct times: MapSet.new(), periods: MapSet.new(), still: []

  @doc """
  From the member's times (`OffCallTime.open_query/2`), away periods, and what D4H had last
  time, nil when it was never read. Empty for a member D4H gets nothing for.
  """
  def build(%Team{} = team, %Member{} = member, times, periods, last, now) do
    if Team.on_call_in_d4h?(team) and OnCall.can_have?(team, member, now),
      do: compare(team, times, periods, last, DateTime.truncate(now, :second)),
      else: %__MODULE__{}
  end

  defp compare(team, times, periods, last, now) do
    had = if last, do: Enum.filter(last.times, &(&1.type == :off)), else: []
    aways = Enum.map(periods, &OnCall.away(&1, team.timezone))
    stretches = stretches(team, times, now)

    %__MODULE__{
      times:
        stretches |> Enum.filter(&due?(&1, now)) |> missing(had, now) |> MapSet.new(& &1.time.id),
      periods: aways |> missing(had, now) |> MapSet.new(& &1.period.id),
      still: still(had, stretches ++ aways, now)
    }
  end

  defp stretches(team, times, now) do
    times
    |> Enum.filter(&(&1.type == :off))
    |> Enum.flat_map(&OffCallTime.stretches(&1, team.timezone, now))
  end

  # Whether D4H should have it by now. A repeat's days are its own. The last of the 2 weeks
  # is left out: a day that has just come into them waits only for the next sync.
  defp due?(%{time: %{d4h_repeat_id: id}}, _now) when id != nil, do: false
  defp due?(%{on: nil}, _now), do: true

  defp due?(stretch, now) do
    shown = DateTime.add(now, Plan.ahead_days() - 1, :day)
    not DateTime.after?(stretch.starts_at, shown)
  end

  defp missing(stretches, had, now) do
    had = Enum.map(had, &Spans.span/1)
    from = DateTime.to_unix(now)

    Enum.filter(stretches, fn stretch ->
      [Spans.span(stretch)] |> Spans.from(from) |> Spans.subtract(had) != []
    end)
  end

  # A repeat's days are D4H's own.
  defp still(had, here, now) do
    {own, repeats} = Enum.split_with(had, &is_nil(&1.d4h_repeat_id))

    for {_from, to} = span <-
          own
          |> Enum.map(&Spans.span/1)
          |> Spans.subtract(Enum.map(here ++ repeats, &Spans.span/1)),
        to > DateTime.to_unix(now) do
      {starts_at, ends_at} = Spans.times(span)
      %{starts_at: starts_at, ends_at: ends_at}
    end
  end
end
