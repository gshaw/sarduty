defmodule App.Model.OnCall do
  @moduledoc """
  Whether a member is on call (#1267), the one home for it. Pure.

  A member is on call unless an off call time or an away period covers now. One D4H starts
  off call is the other way around: off call unless an on call time covers now. Away is
  always off call, for whole days on the team's clock. Off call never changes a member's
  standing.
  """
  alias App.Model.Member
  alias App.Model.MemberAwayPeriod
  alias App.Model.OffCallTime
  alias App.Model.Team
  alias Service.Convert

  @doc """
  - `until` is when `on?` next changes, nil when nothing is coming. It is a `Date`, the
    last day away, when an away period is the last thing keeping them off call.
  - `note` is from the time that covers now, the one that ends last.
  - `covering` is the times that cover now.
  - `upcoming` is what has not started: each time, with only the next day of a repeat,
    and each away period, the soonest first, then each weekly time with a day to come.
  - `count` is how many times and away periods cover now or are still to come, a repeat
    or a weekly time as one.
  """
  defstruct [:on?, :until, :note, :away?, :starts_off?, :covering, :upcoming, :count]

  @doc "Whether D4H has the member off call unless an on call time says otherwise."
  def starts_off?(%Team{d4h_on_call: d4h}, %Member{starts_off_call: off?}),
    do: d4h == true and off?

  @doc """
  Whether the member can have off call time (R54 of #1267): the one rule every link, the
  form, and every save ask. `:ok`, `{:error, :off}` while the team has On call off, or
  `{:error, :not_theirs}` for a member who is retired, not a person, or off call unless D4H
  says otherwise.
  """
  def check(%Team{} = team, %Member{} = member, now) do
    cond do
      not Team.on_call?(team) -> {:error, :off}
      not Member.current?(member, now) -> {:error, :not_theirs}
      member.not_a_person or starts_off?(team, member) -> {:error, :not_theirs}
      true -> :ok
    end
  end

  def can_have?(team, member, now), do: check(team, member, now) == :ok

  @doc """
  Whether `who` can change the member's off call time: `:team_admin` anyone's, and a
  `Member` only their own, `{:error, :not_yours}`. Then as `check/3`.
  """
  def check_by(%Team{} = team, %Member{} = member, who, now) do
    case who do
      %Member{id: id} when id != member.id -> {:error, :not_yours}
      _own_or_admin when who == :team_admin or is_struct(who, Member) -> check(team, member, now)
    end
  end

  @doc "Why a save from a form left open did nothing, from `check/3`'s reason."
  def refusal(:off, _member), do: "On call is turned off."
  def refusal(:not_theirs, %Member{name: name}), do: "#{name} cannot have off call time."

  def refusal(:still_off, %Member{name: name}),
    do: "An away period or a repeat keeps #{name} off call."

  @doc """
  Whether End off call puts the member on call now (R35 of #1267). Not while they are
  away, which a team admin ends, or during a repeat, which D4H does.
  """
  def can_end?(%__MODULE__{} = on_call) do
    not on_call.on? and not on_call.starts_off? and not on_call.away? and
      on_call.covering != [] and not Enum.any?(on_call.covering, &OffCallTime.repeat?/1)
  end

  @doc "Whether a time entered once covers now, which the Dashboard shows (R41 of #1267)."
  def off_once?(%__MODULE__{} = on_call) do
    not on_call.on? and not on_call.starts_off? and
      Enum.any?(on_call.covering, &(not OffCallTime.weekly?(&1) and not OffCallTime.repeat?(&1)))
  end

  @doc """
  The off call times now or still to come, each once, without the away periods: what a
  member's Standing tab lists. The ones that cover now are first.
  """
  def times(%__MODULE__{} = on_call) do
    (on_call.covering ++ on_call.upcoming)
    |> Enum.filter(&is_struct(&1, OffCallTime))
    |> Enum.uniq_by(&(&1.d4h_repeat_id || &1))
  end

  @doc "The member's `%OnCall{}` at `now`, from their off call times and away periods."
  def of(%Team{} = team, %Member{} = member, times, periods, now) do
    starts_off? = starts_off?(team, member)
    times = stretches(times, if(starts_off?, do: :on, else: :off), team.timezone, now)
    aways = open_aways(periods, team.timezone, now)
    on? = on?(starts_off?, times, aways, now)
    # Someone who starts off call is off call then anyway.
    listed_aways = if starts_off?, do: [], else: aways

    %__MODULE__{
      on?: on?,
      until: until(on?, aways, next_change(starts_off?, times, aways, now)),
      note: note(times, now),
      away?: covered?(aways, now),
      starts_off?: starts_off?,
      covering: times |> Enum.filter(&OffCallTime.covers?(&1, now)) |> Enum.map(& &1.time),
      upcoming: upcoming(times, listed_aways, now),
      count: length(once_each(times)) + length(listed_aways)
    }
  end

  # A time that repeats how the member starts changes nothing, so only the other type counts.
  defp stretches(times, type, timezone, now) do
    times
    |> Enum.filter(&(&1.type == type))
    |> Enum.flat_map(&OffCallTime.stretches(&1, timezone, now))
  end

  defp open_aways(periods, timezone, now) do
    periods
    |> Enum.map(&away(&1, timezone))
    |> Enum.filter(&DateTime.after?(&1.ends_at, now))
  end

  @doc "The hours an away period covers: from the start of its first day to the end of its last."
  def away(%MemberAwayPeriod{} = period, timezone) do
    %{
      period: period,
      starts_at: Convert.day_start(period.starts_on, timezone),
      ends_at: period.ends_on |> Date.add(1) |> Convert.day_start(timezone)
    }
  end

  defp covered?(spans, at), do: Enum.any?(spans, &OffCallTime.covers?(&1, at))

  defp on?(starts_off?, times, aways, at),
    do: covered?(times, at) == starts_off? and not covered?(aways, at)

  # The answer only changes where a time or an away period starts or ends.
  defp next_change(starts_off?, times, aways, now) do
    on? = on?(starts_off?, times, aways, now)

    (times ++ aways)
    |> Enum.flat_map(&[&1.starts_at, &1.ends_at])
    |> Enum.filter(&DateTime.after?(&1, now))
    |> Enum.sort(DateTime)
    |> Enum.find(&(on?(starts_off?, times, aways, &1) != on?))
  end

  defp until(_on?, _aways, nil), do: nil
  defp until(true, _aways, at), do: at

  defp until(false, aways, at),
    do:
      Enum.find_value(aways, at, &(DateTime.compare(&1.ends_at, at) == :eq && &1.period.ends_on))

  defp note(times, now) do
    case Enum.filter(times, &OffCallTime.covers?(&1, now)) do
      [] -> nil
      covering -> Enum.max_by(covering, & &1.ends_at, DateTime).time.note
    end
  end

  defp upcoming(times, aways, now) do
    {weekly, once} =
      times |> to_come(now) |> once_each() |> Enum.split_with(&OffCallTime.weekly?(&1.time))

    dated = Enum.sort_by(once ++ to_come(aways, now), & &1.starts_at, DateTime)
    Enum.map(dated ++ weekly, &(&1[:time] || &1.period))
  end

  defp to_come(spans, now), do: Enum.filter(spans, &DateTime.after?(&1.starts_at, now))

  # Each day of a repeat is a time of its own, and each day of a weekly time is one here.
  defp once_each(stretches) do
    stretches
    |> Enum.sort_by(& &1.starts_at, DateTime)
    |> Enum.uniq_by(&(&1.time.d4h_repeat_id || &1.time))
  end
end
