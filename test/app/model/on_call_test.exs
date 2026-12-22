defmodule App.Model.OnCallTest do
  use ExUnit.Case, async: true

  alias App.Model.Member
  alias App.Model.MemberAwayPeriod
  alias App.Model.OffCallTime
  alias App.Model.OnCall
  alias App.Model.Team

  # Tuesday, 10:30 in Vancouver, which is UTC-7.
  @timezone "America/Vancouver"
  @now ~U[2026-12-22 17:30:00Z]

  @team %Team{timezone: @timezone, d4h_on_call: true}
  @member %Member{name: "Avery Chen"}
  @starts_off %Member{name: "Avery Chen", starts_off_call: true}

  defp of(times, periods \\ [], opts \\ []) do
    team = Keyword.get(opts, :team, @team)
    member = Keyword.get(opts, :member, @member)
    OnCall.of(team, member, times, periods, Keyword.get(opts, :now, @now))
  end

  # A time from and to a day and time on the team's clock.
  defp off(from, to, attrs \\ []), do: time(:off, from, to, attrs)
  defp on(from, to, attrs \\ []), do: time(:on, from, to, attrs)

  defp time(type, from, to, attrs) do
    struct!(
      %OffCallTime{
        type: type,
        starts_at: local(from),
        ends_at: local(to),
        d4h_duty_id: System.unique_integer([:positive])
      },
      attrs
    )
  end

  defp local({date, time}), do: Service.Convert.local_to_utc(date, time, @timezone)

  defp away(starts_on, ends_on), do: %MemberAwayPeriod{starts_on: starts_on, ends_on: ends_on}

  test "with nothing coming, a member is on call with no end" do
    assert %OnCall{on?: true, until: nil, note: nil, away?: false, upcoming: [], count: 0} =
             of([])
  end

  test "an off call time that covers now takes them off call until it ends" do
    time = off({~D[2026-12-21], ~T[18:00:00]}, {~D[2026-12-27], ~T[18:00:00]}, note: "Skiing")

    assert %OnCall{on?: false, until: until, note: "Skiing", upcoming: [], count: 1} = of([time])
    assert until == time.ends_at
  end

  test "a time starts on its first minute and is over on its last" do
    time = off({~D[2026-12-22], ~T[08:00:00]}, {~D[2026-12-22], ~T[18:00:00]})

    refute of([time], [], now: time.starts_at).on?

    assert %OnCall{on?: true, until: nil, upcoming: [], count: 0} =
             of([time], [], now: time.ends_at)
  end

  test "on call until the next off call time starts" do
    soon = off({~D[2026-12-30], ~T[08:00:00]}, {~D[2026-12-30], ~T[20:00:00]})
    later = off({~D[2027-01-02], ~T[08:00:00]}, {~D[2027-01-02], ~T[18:00:00]})

    assert %OnCall{on?: true, until: until, note: nil, upcoming: [^soon, ^later], count: 2} =
             of([later, soon])

    assert until == soon.starts_at
  end

  test "times that touch or overlap count as one" do
    first = off({~D[2026-12-22], ~T[08:00:00]}, {~D[2026-12-22], ~T[12:00:00]}, note: "Dentist")
    touching = off({~D[2026-12-22], ~T[12:00:00]}, {~D[2026-12-22], ~T[16:00:00]})
    overlapping = off({~D[2026-12-22], ~T[15:00:00]}, {~D[2026-12-23], ~T[09:00:00]})
    apart = off({~D[2026-12-23], ~T[09:01:00]}, {~D[2026-12-23], ~T[10:00:00]})

    assert %OnCall{on?: false, until: until, note: "Dentist", count: 4} =
             of([first, touching, overlapping, apart])

    assert until == overlapping.ends_at
  end

  test "of two times that cover now, the note is from the one that ends last" do
    short = off({~D[2026-12-22], ~T[07:00:00]}, {~D[2026-12-22], ~T[16:00:00]}, note: "At work")
    long = off({~D[2026-12-21], ~T[18:00:00]}, {~D[2026-12-27], ~T[18:00:00]}, note: "Skiing")

    assert %OnCall{note: "Skiing", upcoming: [], count: 2} = of([short, long])
  end

  describe "away" do
    test "is off call for whole days, up to midnight on the team's clock" do
      period = away(~D[2026-12-12], ~D[2027-01-11])

      assert %OnCall{on?: false, until: ~D[2027-01-11], away?: true, note: nil, count: 1} =
               of([], [period])

      last_minute = local({~D[2027-01-11], ~T[23:59:59]})
      assert %OnCall{on?: false, until: ~D[2027-01-11]} = of([], [period], now: last_minute)

      midnight = local({~D[2027-01-12], ~T[00:00:00]})

      assert %OnCall{on?: true, until: nil, away?: false, count: 0} =
               of([], [period], now: midnight)
    end

    test "to come ends the on call time when its first day starts" do
      period = away(~D[2027-01-04], ~D[2027-01-11])

      assert %OnCall{on?: true, until: until, away?: false, upcoming: [^period], count: 1} =
               of([], [period])

      assert until == local({~D[2027-01-04], ~T[00:00:00]})
    end

    test "with an off call time, the last to end decides whether there is a time" do
      time = off({~D[2026-12-21], ~T[18:00:00]}, {~D[2026-12-27], ~T[18:00:00]}, note: "Skiing")

      assert %OnCall{on?: false, away?: true, until: ~D[2027-01-11], note: "Skiing", count: 2} =
               of([time], [away(~D[2026-12-12], ~D[2027-01-11])])

      assert %OnCall{on?: false, away?: true, until: until} =
               of([time], [away(~D[2026-12-12], ~D[2026-12-23])])

      assert until == time.ends_at
    end

    test "touching an off call time counts as one with it" do
      time = off({~D[2026-12-24], ~T[00:00:00]}, {~D[2026-12-26], ~T[18:00:00]})

      assert %OnCall{on?: false, until: until, upcoming: [^time]} =
               of([time], [away(~D[2026-12-12], ~D[2026-12-23])])

      assert until == time.ends_at
    end
  end

  describe "a repeat" do
    # Weekday mornings from today, each day its own duty.
    defp days(range, repeat_id) do
      for {date, n} <- Enum.with_index(range) do
        off({date, ~T[07:00:00]}, {date, ~T[16:00:00]},
          note: "At work",
          d4h_duty_id: 100 + n,
          d4h_repeat_id: repeat_id
        )
      end
    end

    test "counts once, and shows its next day" do
      times = days(Date.range(~D[2026-12-22], ~D[2026-12-31]), 100)
      [_today, tomorrow | _rest] = times

      assert %OnCall{on?: false, until: until, upcoming: [^tomorrow], count: 1} = of(times)
      assert until == local({~D[2026-12-22], ~T[16:00:00]})
    end

    test "still counts once when its first day has ended, and when the first is another day" do
      evening = local({~D[2026-12-22], ~T[20:00:00]})
      range = Date.range(~D[2026-12-22], ~D[2026-12-31])

      assert %OnCall{on?: true, count: 1} = of(days(range, 100), [], now: evening)

      [_deleted | rest] = days(range, 101)
      assert %OnCall{on?: true, count: 1, upcoming: [%{d4h_duty_id: 101}]} = of(rest)
    end

    test "with no repeat id is a time of its own each day" do
      times = days(Date.range(~D[2026-12-23], ~D[2026-12-25]), nil)
      assert %OnCall{upcoming: ^times, count: 3} = of(times)
    end
  end

  describe "a member who starts off call" do
    test "is off call, with no end, unless on call time covers now" do
      assert %OnCall{on?: false, until: nil, starts_off?: true, upcoming: [], count: 0} =
               of([], [], member: @starts_off)
    end

    test "is on call for the length of an on call time" do
      time = on({~D[2026-12-22], ~T[08:00:00]}, {~D[2026-12-22], ~T[18:00:00]}, note: "Covering")

      assert %OnCall{on?: true, until: until, note: "Covering", count: 1} =
               of([time], [], member: @starts_off)

      assert until == time.ends_at
    end

    test "is off call until the next on call time" do
      time = on({~D[2026-12-24], ~T[08:00:00]}, {~D[2026-12-24], ~T[18:00:00]})

      assert %OnCall{on?: false, until: until, upcoming: [^time], count: 1} =
               of([time], [], member: @starts_off)

      assert until == time.starts_at
    end

    test "is off call while away, whatever on call time says" do
      time = on({~D[2026-12-20], ~T[08:00:00]}, {~D[2027-02-01], ~T[18:00:00]})
      now_away = away(~D[2026-12-12], ~D[2027-01-11])
      to_come = away(~D[2027-01-20], ~D[2027-01-25])

      assert %OnCall{on?: false, away?: true, until: ~D[2027-01-11], upcoming: [], count: 1} =
               of([time], [now_away, to_come], member: @starts_off)

      assert %OnCall{on?: true, until: until} = of([time], [to_come], member: @starts_off)
      assert until == local({~D[2027-01-20], ~T[00:00:00]})
    end

    test "starts on call on a team without on call in D4H" do
      for d4h <- [false, nil] do
        assert %OnCall{on?: true, starts_off?: false} =
                 of([], [], member: @starts_off, team: %{@team | d4h_on_call: d4h})
      end
    end
  end

  test "a time that repeats how a member starts changes nothing" do
    from = {~D[2026-12-22], ~T[08:00:00]}
    to = {~D[2026-12-22], ~T[18:00:00]}

    assert %OnCall{on?: true, until: nil, upcoming: [], count: 0} = of([on(from, to)])

    assert %OnCall{on?: false, until: nil, upcoming: [], count: 0} =
             of([off(from, to)], [], member: @starts_off)
  end

  test "the lists count members who are active or away" do
    away = {:away, away(~D[2026-12-12], ~D[2027-01-11])}
    assert Enum.all?([:active, away], &OnCall.counted?/1)

    refute Enum.any?([:retired, :retiring, :not_a_person], &OnCall.counted?/1)
  end
end
