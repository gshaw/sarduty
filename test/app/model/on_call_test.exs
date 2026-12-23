defmodule App.Model.OnCallTest do
  use ExUnit.Case, async: true

  alias App.Model.Member
  alias App.Model.MemberAwayPeriod
  alias App.Model.OffCallTime
  alias App.Model.OnCall
  alias App.Model.Team

  @timezone "America/Vancouver"
  @now Service.Convert.local_to_utc(~D[2026-12-22], ~T[10:30:00], @timezone)

  @team %Team{timezone: @timezone, d4h_on_call: true}
  @member %Member{name: "Avery Chen"}
  @starts_off %Member{name: "Avery Chen", starts_off_call: true}

  defp of(times, periods \\ [], opts \\ []) do
    team = Keyword.get(opts, :team, @team)
    member = Keyword.get(opts, :member, @member)
    OnCall.of(team, member, times, periods, Keyword.get(opts, :now, @now))
  end

  defp off(from, to, attrs \\ []), do: time(:off, from, to, attrs)
  defp on(from, to, attrs \\ []), do: time(:on, from, to, attrs)

  defp time(type, from, to, attrs) do
    struct!(
      %OffCallTime{
        id: System.unique_integer([:positive]),
        type: type,
        starts_at: local(from),
        ends_at: local(to)
      },
      attrs
    )
  end

  # Tuesday is 2, today.
  defp weekly(days, start, finish, attrs \\ []) do
    struct!(
      %OffCallTime{
        id: System.unique_integer([:positive]),
        type: :off,
        days: days,
        start_time: start,
        finish_time: finish,
        last_on: ~D[2027-03-26]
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
    # Mornings from today, each day a time of its own.
    defp days(range, repeat_id) do
      for {date, n} <- Enum.with_index(range) do
        off({date, ~T[07:00:00]}, {date, ~T[16:00:00]},
          id: 100 + n,
          note: "At work",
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
      assert %OnCall{on?: true, count: 1, upcoming: [%{id: 101}]} = of(rest)
    end

    test "with no repeat id is a time of its own each day" do
      times = days(Date.range(~D[2026-12-23], ~D[2026-12-25]), nil)
      assert %OnCall{upcoming: ^times, count: 3} = of(times)
    end
  end

  describe "a weekly time" do
    test "is off call on its days, and on call between them" do
      work = weekly([1, 2, 3, 4, 5], ~T[07:00:00], ~T[16:00:00], note: "At work")

      assert %OnCall{on?: false, until: until, note: "At work", upcoming: upcoming, count: 1} =
               of([work])

      assert until == local({~D[2026-12-22], ~T[16:00:00]})
      # Its next day is still to come, so it is listed too.
      assert upcoming == [work]

      evening = local({~D[2026-12-22], ~T[20:00:00]})

      assert %OnCall{on?: true, until: until, note: nil, upcoming: [^work], count: 1} =
               of([work], [], now: evening)

      assert until == local({~D[2026-12-23], ~T[07:00:00]})
    end

    test "with a finish before its start covers the night, and the morning after" do
      nights = weekly([1], ~T[22:00:00], ~T[11:00:00], last_on: ~D[2026-12-21])
      # Tuesday 10:30, in Monday's night, which was the last.
      assert %OnCall{on?: false, until: until, upcoming: [], count: 1} = of([nights])
      assert until == local({~D[2026-12-22], ~T[11:00:00]})
      assert %OnCall{on?: true, until: nil, count: 0} = of([nights], [], now: until)
    end

    test "leaves out the days ended or changed by themselves" do
      work = weekly([2, 3], ~T[07:00:00], ~T[16:00:00], skipped_on: [~D[2026-12-22]])
      assert %OnCall{on?: true, until: until, upcoming: [^work]} = of([work])
      assert until == local({~D[2026-12-23], ~T[07:00:00]})
    end

    test "is listed after every time with a date" do
      work = weekly([3], ~T[07:00:00], ~T[16:00:00])
      trip = off({~D[2027-01-20], ~T[07:00:00]}, {~D[2027-01-22], ~T[16:00:00]})
      period = away(~D[2027-02-01], ~D[2027-02-03])
      assert %OnCall{upcoming: [^trip, ^period, ^work], count: 3} = of([work, trip], [period])
    end
  end

  describe "ending off call" do
    test "works for times here, and not while away or in a D4H repeat" do
      once = off({~D[2026-12-22], ~T[08:00:00]}, {~D[2026-12-22], ~T[18:00:00]})
      repeat = %{once | id: 7, d4h_repeat_id: 7}
      work = weekly([2], ~T[07:00:00], ~T[16:00:00])
      away = away(~D[2026-12-20], ~D[2026-12-28])

      assert [once] |> of() |> OnCall.can_end?()
      assert [work, once] |> of() |> OnCall.can_end?()
      refute [] |> of() |> OnCall.can_end?()
      refute [repeat] |> of() |> OnCall.can_end?()
      refute [once, repeat] |> of() |> OnCall.can_end?()
      refute [once] |> of([away]) |> OnCall.can_end?()
      refute [] |> of([], member: @starts_off) |> OnCall.can_end?()
    end

    test "is on the Dashboard only for a time entered once" do
      once = off({~D[2026-12-22], ~T[08:00:00]}, {~D[2026-12-22], ~T[18:00:00]})
      work = weekly([2], ~T[07:00:00], ~T[16:00:00])

      assert [once, work] |> of() |> OnCall.off_once?()
      refute [work] |> of() |> OnCall.off_once?()
      refute [%{once | d4h_repeat_id: 7}] |> of() |> OnCall.off_once?()
      refute [] |> of([away(~D[2026-12-20], ~D[2026-12-28])]) |> OnCall.off_once?()
      refute [once] |> of([], now: once.ends_at) |> OnCall.off_once?()
    end
  end

  describe "who can have off call time" do
    test "every current member, on a team with On call on, whether D4H has it or not" do
      for d4h <- [true, false, nil] do
        team = %{@team | on_call_enabled: true, d4h_on_call: d4h}
        assert OnCall.check(team, @member, @now) == :ok
        assert OnCall.check(%{team | on_call_enabled: false}, @member, @now) == {:error, :off}
      end
    end

    test "not one who is retired, not a person, or off call unless D4H says otherwise" do
      team = %{@team | on_call_enabled: true}
      retired = %{@member | left_at: DateTime.add(@now, -1, :day)}

      for member <- [retired, %{@member | not_a_person: true}, @starts_off],
          do: assert(OnCall.check(team, member, @now) == {:error, :not_theirs})

      assert OnCall.check(%{team | d4h_on_call: false}, @starts_off, @now) == :ok
    end

    test "a member changes only their own, and a team admin anyone's" do
      team = %{@team | on_call_enabled: true}
      member = %{@member | id: 1}
      assert OnCall.check_by(team, member, member, @now) == :ok
      assert OnCall.check_by(team, member, :team_admin, @now) == :ok
      assert OnCall.check_by(team, member, %{member | id: 2}, @now) == {:error, :not_yours}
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
end
