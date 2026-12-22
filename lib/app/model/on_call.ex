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
  alias App.Model.Standing
  alias App.Model.Team
  alias Service.Convert

  @doc """
  - `until` is when `on?` next changes, nil when nothing is coming. It is a `Date`, the
    last day away, when an away period is the last thing keeping them off call.
  - `note` is from the time that covers now, the one that ends last.
  - `upcoming` is what has not started, the soonest first: each time, with only the next
    day of a repeat, and each away period.
  - `count` is how many times and away periods cover now or are still to come, a repeat
    as one.
  """
  defstruct [:on?, :until, :note, :away?, :starts_off?, :upcoming, :count]

  @doc "Whether the lists and their counts have a member of this standing (App.Model.Standing)."
  def counted?(standing), do: Standing.kind(standing) in [:active, :away]

  @doc "Whether D4H has the member off call unless an on call time says otherwise."
  def starts_off?(%Team{d4h_on_call: d4h}, %Member{starts_off_call: off?}),
    do: d4h == true and off?

  @doc "The member's `%OnCall{}` at `now`, from their off call times and away periods."
  def of(%Team{} = team, %Member{} = member, times, periods, now) do
    starts_off? = starts_off?(team, member)
    times = open_times(times, if(starts_off?, do: :on, else: :off), now)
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
      upcoming: upcoming(times, listed_aways, now),
      count: length(repeats_once(times)) + length(listed_aways)
    }
  end

  # A time that repeats how the member starts changes nothing, so only the other type counts.
  defp open_times(times, type, now),
    do: Enum.filter(times, &(&1.type == type and DateTime.after?(&1.ends_at, now)))

  defp open_aways(periods, timezone, now) do
    periods
    |> Enum.map(&away(&1, timezone))
    |> Enum.filter(&DateTime.after?(&1.ends_at, now))
  end

  defp away(%MemberAwayPeriod{} = period, timezone) do
    %{
      period: period,
      starts_at: Convert.day_start(period.starts_on, timezone),
      ends_at: period.ends_on |> Date.add(1) |> Convert.day_start(timezone)
    }
  end

  defp covers?(span, at),
    do: not DateTime.after?(span.starts_at, at) and DateTime.after?(span.ends_at, at)

  defp covered?(spans, at), do: Enum.any?(spans, &covers?(&1, at))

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
    case Enum.filter(times, &covers?(&1, now)) do
      [] -> nil
      covering -> Enum.max_by(covering, & &1.ends_at, DateTime).note
    end
  end

  defp upcoming(times, aways, now) do
    times = times |> Enum.filter(&DateTime.after?(&1.starts_at, now)) |> repeats_once()
    aways = Enum.filter(aways, &DateTime.after?(&1.starts_at, now))

    (times ++ aways)
    |> Enum.sort_by(& &1.starts_at, DateTime)
    |> Enum.map(fn
      %OffCallTime{} = time -> time
      %{period: period} -> period
    end)
  end

  defp repeats_once(times) do
    times
    |> Enum.sort_by(& &1.starts_at, DateTime)
    |> Enum.uniq_by(&(&1.d4h_repeat_id || &1.d4h_duty_id))
  end
end
