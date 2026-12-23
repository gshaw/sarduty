defmodule App.Operation.MatchOffCallTest do
  use App.DataCase

  import App.AccountsFixtures
  import App.DataFixtures

  alias App.Adapter.D4H
  alias App.Adapter.D4H.Duty
  alias App.DutyStub
  alias App.Model.ChangeSet
  alias App.Model.ChangeSetRow
  alias App.Model.D4HOffCallList
  alias App.Model.D4HOffCallTime
  alias App.Model.MemberAwayPeriod
  alias App.Model.OffCallTime
  alias App.Model.OnCall
  alias App.Operation.AddAwayPeriod
  alias App.Operation.AddOffCallTime
  alias App.Operation.ChangeOffCallTime
  alias App.Operation.DeleteAwayPeriod
  alias App.Operation.EndAwayPeriod
  alias App.Operation.EndOffCall
  alias App.Operation.MatchOffCall

  # Midnight in Vancouver on Friday, January 1, 2027. Hours below count from it, so the
  # day an away period starts on is a multiple of 24.
  @timezone "America/Vancouver"
  @now ~U[2027-01-01 07:00:00Z]
  @early ~U[2026-12-30 07:00:00Z]

  defp h(hours), do: DateTime.add(@now, hours, :hour)

  defp once(id, from, to, attrs \\ []) do
    struct!(
      %OffCallTime{id: id, type: :off, starts_at: h(from), ends_at: h(to), changed_at: @early},
      attrs
    )
  end

  # Fridays, from 10:00 to 18:00: 10 to 18, 178 to 186, 346 to 354, and on.
  defp weekly(id, attrs \\ []) do
    struct!(
      %OffCallTime{
        id: id,
        type: :off,
        days: [5],
        start_time: ~T[10:00:00],
        finish_time: ~T[18:00:00],
        last_on: ~D[2027-03-26],
        changed_at: @early
      },
      attrs
    )
  end

  defp away(id, starts_on, ends_on),
    do: %MemberAwayPeriod{id: id, starts_on: starts_on, ends_on: ends_on, reason: "Surgery"}

  defp duty(from, to, attrs \\ []) do
    struct!(
      %Duty{type: :off, starts_at: h(from), ends_at: h(to), updated_at: @early},
      attrs
    )
  end

  defp had(duties, attrs \\ []) do
    struct!(
      %D4HOffCallList{
        id: 1,
        read_at: DateTime.add(@now, -10, :minute),
        times: Enum.map(duties, &D4HOffCallTime.build/1)
      },
      attrs
    )
  end

  defp span({from, to}), do: {unix(from), unix(to)}
  defp unix(hours), do: hours |> h() |> DateTime.to_unix()

  # What the plan does, in hours from `@now`. `was` is what D4H had last time, the same as
  # `d4h` unless told otherwise.
  defp plan(times, opts \\ []) do
    d4h = Keyword.get(opts, :d4h, [])

    state =
      Map.merge(
        %{aways: [], send?: true, last: had(Keyword.get(opts, :was, d4h))},
        opts |> Keyword.take([:aways, :send?, :last]) |> Map.new()
      )

    sent = for {type, hours} <- Keyword.get(opts, :sent, []), do: {type, span(hours)}

    state
    |> Map.merge(%{times: times, duties: d4h, sent: sent, timezone: @timezone})
    |> MatchOffCall.plan(Keyword.get(opts, :now, @now))
    |> in_hours()
  end

  defp in_hours(plan) do
    %{
      insert: Enum.map(plan.insert, &{hours(&1), &1.note}),
      update: Map.new(plan.update, fn {time, changes} -> {time.id, changes(time, changes)} end),
      delete: Enum.map(plan.delete, & &1.id),
      off: Enum.map(plan.off, &hours/1),
      on: Enum.map(plan.on, &hours/1)
    }
  end

  defp hours({from, to}),
    do: {div(from - DateTime.to_unix(@now), 3600), div(to - DateTime.to_unix(@now), 3600)}

  defp hours(time), do: time |> Service.Spans.span() |> hours()

  defp changes(time, changes) do
    case Map.split(changes, [:starts_at, :ends_at]) do
      {hours, rest} when hours == %{} -> rest
      {hours, rest} -> Map.put(rest, :hours, time |> struct!(hours) |> hours())
    end
  end

  @nothing %{insert: [], update: %{}, delete: [], off: [], on: []}

  describe "plan/2, what D4H gets" do
    test "with nothing changed, or nothing at all, does nothing" do
      assert plan([]) == @nothing
      assert plan([once(1, 10, 20)], d4h: [duty(10, 20)]) == @nothing
    end

    test "only the stretches where D4H differs, from now on" do
      assert plan([once(1, -5, 20)]) == %{@nothing | off: [{0, 20}]}
      assert plan([once(1, 10, 20), once(2, 20, 25)], d4h: [duty(10, 20)]).off == [{20, 25}]
      assert plan([once(1, 10, 20), once(2, 15, 30), once(3, 40, 50)]).off == [{10, 30}, {40, 50}]
    end

    test "a weekly time's days in the next 2 weeks" do
      # January 1, 8, and 15, the last one 14 days and 10 hours on.
      assert plan([weekly(1)]).off == [{10, 18}, {178, 186}]
      assert plan([weekly(1)], now: h(9), d4h: [duty(10, 18), duty(178, 186)]).off == []

      assert plan([weekly(1)], now: h(10), d4h: [duty(10, 18), duty(178, 186)]).off == [
               {346, 354}
             ]
    end

    test "an away period's whole days, as one with the times that touch them" do
      aways = [away(1, ~D[2027-01-02], ~D[2027-01-03])]
      assert plan([], aways: aways).off == [{24, 72}]
      assert plan([once(1, 20, 30)], aways: aways).off == [{20, 72}]
      assert plan([once(1, 20, 30)], aways: aways, d4h: [duty(20, 30)]).off == [{30, 72}]
    end

    test "on call only where nothing here covers off call D4H still has" do
      gone = once(1, 10, 20, removed_at: @now)
      assert plan([gone], d4h: [duty(10, 20)]).on == [{10, 20}]
      assert plan([gone, once(2, 15, 30)], d4h: [duty(10, 30)]).on == [{10, 15}]
      # A weekly day past the 2 weeks still counts as covered.
      assert plan([weekly(1)], d4h: [duty(10, 18), duty(178, 186), duty(346, 354)]) == @nothing
    end

    test "a weekly day inside an away period is one time there, and nothing goes" do
      aways = [away(1, ~D[2026-12-31], ~D[2027-01-10])]
      assert plan([weekly(1)], aways: aways, d4h: [duty(-24, 240)]) == @nothing
    end

    test "nothing for a member who is not sent, whose times still follow D4H" do
      aways = [away(1, ~D[2027-01-02], ~D[2027-01-03])]
      times = [once(1, 10, 20), once(2, 80, 90)]

      assert plan(times,
               aways: aways,
               d4h: [duty(10, 20)],
               was: [duty(10, 20), duty(80, 90)],
               send?: false
             ) ==
               %{@nothing | delete: [2]}
    end
  end

  describe "plan/2, taking D4H's change" do
    test "a new time comes with its note, its start kept once it has begun" do
      assert plan([], d4h: [duty(10, 20, note: "Skiing")], was: []) ==
               %{@nothing | insert: [{{10, 20}, "Skiing"}]}

      assert plan([], d4h: [duty(-5, 20)], was: []).insert == [{{-5, 20}, nil}]
    end

    test "a longer or shorter one changes the time here, and keeps its note here" do
      time = once(1, 10, 20, note: "Skiing")

      for {from, to} <- [{10, 25}, {10, 15}, {5, 20}, {12, 20}, {12, 25}, {5, 25}] do
        assert plan([time], d4h: [duty(from, to)], was: [duty(10, 20)]) ==
                 %{@nothing | update: %{1 => %{hours: {from, to}}}}
      end
    end

    test "a deleted one is deleted, and one that had begun ends" do
      assert plan([once(1, 10, 20)], was: [duty(10, 20)]) == %{@nothing | delete: [1]}

      assert plan([once(1, -5, 20)], was: [duty(-5, 20)]) ==
               %{@nothing | update: %{1 => %{hours: {-5, 0}}}}
    end

    test "one cut in two here is two" do
      assert plan([once(1, 10, 20, note: "Skiing")],
               d4h: [duty(10, 12), duty(15, 20)],
               was: [duty(10, 20)]
             ) ==
               %{@nothing | update: %{1 => %{hours: {10, 12}}}, insert: [{{15, 20}, "Skiing"}]}
    end

    test "only the day that changed leaves a weekly time" do
      was = [duty(10, 18), duty(178, 186)]
      time = weekly(1, note: "Work")

      assert plan([time], d4h: [duty(10, 18)], was: was) ==
               %{@nothing | update: %{1 => %{skipped_on: [~D[2027-01-08]]}}}

      assert plan([time], d4h: [duty(10, 18), duty(178, 183)], was: was) ==
               %{
                 @nothing
                 | update: %{1 => %{skipped_on: [~D[2027-01-08]]}},
                   insert: [{{178, 183}, "Work"}]
               }

      assert plan([time], d4h: [duty(10, 18), duty(178, 190)], was: was) ==
               %{
                 @nothing
                 | update: %{1 => %{skipped_on: [~D[2027-01-08]]}},
                   insert: [{{178, 190}, "Work"}]
               }
    end

    test "a day that has just come into the 2 weeks is no one's change" do
      # D4H was read at 9 hours, before January 15 came into view. A time added beside it
      # there is taken, and the day is still sent.
      was = [duty(178, 186)]
      last = had(was, read_at: h(9))

      assert plan([weekly(1)],
               now: h(20),
               last: last,
               d4h: [duty(354, 360, updated_at: h(15)) | was]
             ) ==
               %{@nothing | insert: [{{354, 360}, nil}], off: [{346, 354}]}
    end

    test "a note changed or cleared there replaces the one here" do
      time = once(1, 10, 20, note: "Skiing")

      assert plan([time], d4h: [duty(10, 20, note: "Home")], was: [duty(10, 20)]).update ==
               %{1 => %{note: "Home"}}

      assert plan([time], d4h: [duty(10, 20)], was: [duty(10, 20, note: "Skiing")]).update ==
               %{1 => %{note: nil}}

      # Not one that is only not the same as here.
      assert plan([time], d4h: [duty(10, 20, note: "Home")]) == @nothing
    end

    test "a note on one day of a weekly time makes that day its own" do
      was = [duty(10, 18), duty(178, 186)]

      assert plan([weekly(1)], d4h: [duty(10, 18), duty(178, 186, note: "Dentist")], was: was) ==
               %{
                 @nothing
                 | update: %{1 => %{skipped_on: [~D[2027-01-08]]}},
                   insert: [{{178, 186}, "Dentist"}]
               }
    end

    test "a note SAR Duty's own write dropped, by joining or splitting its time, stays here" do
      time = once(1, 10, 20, note: "Skiing")
      was = [duty(10, 20, note: "Skiing")]

      assert plan([time, once(2, 20, 25)], d4h: [duty(10, 25)], was: was, sent: [off: {20, 25}]) ==
               @nothing

      assert plan([%{time | ends_at: h(12)}, once(2, 15, 20)],
               d4h: [duty(10, 12), duty(15, 20)],
               was: was,
               sent: [on: {12, 15}]
             ) == @nothing

      # One someone wrote since is still theirs.
      assert plan([time, once(2, 20, 25)],
               d4h: [duty(10, 25, note: "Home")],
               was: was,
               sent: [off: {20, 25}]
             ).update == %{1 => %{note: "Home"}, 2 => %{note: "Home"}}
    end

    test "what SAR Duty sent is not a change there, even one D4H never answered" do
      # Moved from 10-12 to 11-13 here: the first write went, the second may have.
      moved = [once(1, 11, 13, changed_at: @now), once(2, 10, 12, removed_at: @now)]
      sent = [off: {12, 13}, on: {10, 11}]

      assert plan(moved, d4h: [duty(10, 13)], was: [duty(10, 12)], sent: sent) ==
               %{@nothing | on: [{10, 11}]}

      assert plan(moved, d4h: [duty(11, 13)], was: [duty(10, 12)], sent: sent) == @nothing
    end

    test "D4H read for the first time takes everything there, and clears nothing" do
      assert plan([once(1, 10, 20), once(2, 40, 50)],
               d4h: [duty(15, 25), duty(60, 70)],
               last: nil
             ) ==
               %{
                 @nothing
                 | update: %{1 => %{hours: {10, 25}}},
                   insert: [{{60, 70}, nil}],
                   off: [{10, 15}, {40, 50}]
               }
    end

    test "a time missing after D4H had on call off is sent again, not deleted" do
      last = had([duty(10, 20)], interrupted: true)
      assert plan([once(1, 10, 20)], last: last) == %{@nothing | off: [{10, 20}]}
    end
  end

  describe "plan/2, changed on both sides" do
    # Ends at 18 here and in D4H. Then 17 here, and 20 there.
    defp ended_both(here_at, there_at) do
      plan(
        [
          once(1, 8, 17, changed_at: here_at),
          once(2, 8, 18, removed_at: here_at)
        ],
        d4h: [duty(8, 20, updated_at: there_at)],
        was: [duty(8, 18)]
      )
    end

    test "the later change is kept whole, never a gap" do
      assert ended_both(h(-1), h(-2)) == %{@nothing | on: [{17, 20}]}
      assert ended_both(h(-2), h(-1)) == %{@nothing | update: %{1 => %{hours: {8, 20}}}}
      # A tie sends nothing.
      assert ended_both(h(-1), h(-1)).on == []
    end

    test "a change to another of their times does not decide it" do
      for other <- [@early, @now] do
        assert plan(
                 [
                   once(1, 8, 17, changed_at: h(-2)),
                   once(2, 8, 18, removed_at: h(-2)),
                   once(3, 40, 50, changed_at: other)
                 ],
                 d4h: [duty(8, 20, updated_at: h(-1)), duty(40, 50)],
                 was: [duty(8, 18), duty(40, 50)]
               ) == %{@nothing | update: %{1 => %{hours: {8, 20}}}}
      end
    end

    test "an unsent change here beats a deletion there, which has no date" do
      times = [once(1, 8, 17, changed_at: h(-2)), once(2, 8, 18, removed_at: h(-2))]
      assert plan(times, was: [duty(8, 18)]) == %{@nothing | off: [{8, 17}]}
    end

    test "a note changed there counts, and the two never mix" do
      times = fn at -> [once(1, 11, 13, changed_at: at), once(2, 10, 12, removed_at: at)] end
      d4h = [duty(10, 12, note: "Home", updated_at: h(-1))]

      assert -2 |> h() |> times.() |> plan(d4h: d4h, was: [duty(10, 12)]) ==
               %{@nothing | update: %{1 => %{hours: {10, 12}, note: "Home"}}}

      assert 0 |> h() |> times.() |> plan(d4h: d4h, was: [duty(10, 12)]) ==
               %{@nothing | off: [{12, 13}], on: [{10, 11}]}
    end

    test "a note changed here since D4H was last read counts, with the hours as they were" do
      edited = [once(1, 10, 20, note: "Whistler", changed_at: h(-1))]
      unread = had([duty(10, 20)], read_at: h(-3))
      noted = fn hours -> [duty(10, 20, note: "Home", updated_at: h(hours))] end

      assert plan(edited, d4h: noted.(-2), last: unread) == @nothing
      assert plan(edited, last: unread) == %{@nothing | off: [{10, 20}]}
      assert plan(edited, d4h: noted.(0), last: unread).update == %{1 => %{note: "Home"}}

      # D4H was read since, so what it changed after that is later.
      read = had([duty(10, 20)], read_at: h(-1))
      assert plan(edited, d4h: noted.(0), last: read).update == %{1 => %{note: "Home"}}
      assert plan(edited, last: read) == %{@nothing | delete: [1]}
    end

    test "a time moved away here and changed there is both, each on its own" do
      assert plan([once(1, 30, 32, changed_at: h(-2)), once(2, 10, 12, removed_at: h(-2))],
               d4h: [duty(10, 13, updated_at: h(-1))],
               was: [duty(10, 12)]
             ) == %{@nothing | insert: [{{10, 13}, nil}], off: [{30, 32}]}
    end
  end

  describe "plan/2, an away period" do
    @aways [%MemberAwayPeriod{id: 1, starts_on: ~D[2027-01-02], ends_on: ~D[2027-01-03]}]

    test "shortened or deleted there is put back" do
      assert plan([], aways: @aways, was: [duty(24, 72)]) == %{@nothing | off: [{24, 72}]}

      assert plan([], aways: @aways, d4h: [duty(24, 48)], was: [duty(24, 72)]) ==
               %{@nothing | off: [{48, 72}]}
    end

    test "made longer there is a time of its own" do
      assert plan([], aways: @aways, d4h: [duty(24, 80, note: "Home")], was: [duty(24, 72)]) ==
               %{@nothing | insert: [{{72, 80}, "Home"}]}
    end

    test "a time under it stays when it is deleted there, and one that sticks out is cut" do
      assert plan([once(1, 30, 40)], aways: @aways, was: [duty(24, 72)]) ==
               %{@nothing | off: [{24, 72}]}

      assert plan([once(1, 60, 90)], aways: @aways, d4h: [duty(24, 70)], was: [duty(24, 90)]) ==
               %{@nothing | update: %{1 => %{hours: {60, 72}}}, off: [{70, 72}]}
    end

    test "ended here, it goes back on call whatever D4H did, less what else covers it" do
      assert plan([], d4h: [duty(24, 72)]).on == [{24, 72}]
      assert plan([once(1, 60, 90)], d4h: [duty(24, 90)]).on == [{24, 60}]

      assert plan([once(1, 60, 90)], d4h: [duty(24, 95, updated_at: @now)], was: [duty(24, 90)]).on ==
               [{24, 60}, {90, 95}]
    end

    test "added here while D4H changed a time beside it: the change is taken, the days sent" do
      assert plan([once(1, 10, 24)],
               aways: @aways,
               d4h: [duty(12, 24, updated_at: @now)],
               was: [duty(10, 24)]
             ) == %{@nothing | update: %{1 => %{hours: {12, 24}}}, off: [{24, 72}]}
    end
  end

  describe "plan/2, a repeat made on D4H's website" do
    defp day(id, from, to, repeat_id \\ 500),
      do: once(id, from, to, d4h_repeat_id: repeat_id, changed_at: nil)

    defp day_duty(from, to, repeat_id \\ 500), do: duty(from, to, d4h_repeat_id: repeat_id)

    test "its days come here, and follow D4H" do
      assert plan([], d4h: [day_duty(10, 18), day_duty(34, 42)], was: []).insert ==
               [{{10, 18}, nil}, {{34, 42}, nil}]

      was = [day_duty(10, 18), day_duty(34, 42)]
      days = [day(1, 10, 18), day(2, 34, 42)]
      assert plan(days, d4h: was) == @nothing
      assert plan(days, d4h: [day_duty(10, 18)], was: was) == %{@nothing | delete: [2]}

      shorter = plan(days, d4h: [day_duty(10, 18), day_duty(34, 38)], was: was)
      assert %{delete: [2], insert: [{{34, 38}, nil}], off: [], on: []} = shorter
    end

    test "time it already covers is not sent, and time beside it is" do
      assert plan([day(1, 10, 18), once(2, 12, 15)], d4h: [day_duty(10, 18)]) == @nothing

      assert plan([day(1, 10, 18), once(2, 15, 25)], d4h: [day_duty(10, 18)]) ==
               %{@nothing | off: [{18, 25}]}
    end

    test "a day joined to the time beside it stays, and stays off call when that one goes" do
      day = day(1, 10, 18)
      joined = [duty(10, 25)]

      # SAR Duty's own write joined them, and the day left its repeat.
      assert plan([day, once(2, 18, 25)],
               d4h: joined,
               was: [day_duty(10, 18)],
               sent: [off: {18, 25}]
             ) ==
               @nothing

      assert plan([day, once(2, 18, 25, removed_at: @now)], d4h: joined) ==
               %{@nothing | on: [{18, 25}]}

      assert plan([day], d4h: [duty(10, 18)]) == @nothing
    end

    test "a joined day someone cut short in D4H is cut here, and never put on call" do
      day = day(1, 10, 18)

      assert plan([day, once(2, 18, 25)], d4h: [duty(10, 15)], was: [duty(10, 25)]) ==
               %{@nothing | update: %{1 => %{hours: {10, 15}}}, delete: [2]}

      # Also when a later change here wins the rest of the stretch.
      times = [day, once(2, 18, 24, changed_at: @now), once(3, 18, 25, removed_at: @now)]

      assert plan(times, d4h: [duty(10, 15, updated_at: h(-1))], was: [duty(10, 25)]) ==
               %{@nothing | update: %{1 => %{hours: {10, 15}}}, off: [{18, 24}]}
    end

    test "a day deleted in D4H leaves the time here it was covering, which is sent" do
      assert plan([day(1, 10, 18), once(2, 12, 15)], was: [day_duty(10, 18)]) ==
               %{@nothing | delete: [1], off: [{12, 15}]}
    end

    test "every day moves when D4H names a new first one, a joined day too" do
      days = [day(1, 10, 18), day(2, 34, 42), day(3, 58, 66)]
      was = [day_duty(10, 18), duty(34, 50), day_duty(58, 66)]

      moved =
        plan([once(4, 42, 50) | days], d4h: [duty(34, 50), day_duty(58, 66, 502)], was: was)

      assert moved ==
               %{
                 @nothing
                 | delete: [1],
                   update: %{2 => %{d4h_repeat_id: 502}, 3 => %{d4h_repeat_id: 502}}
               }
    end

    test "on call time for a member who starts off call only follows D4H" do
      on = fn id, from, to -> once(id, from, to, type: :on, changed_at: nil) end

      assert plan([on.(1, 10, 18), on.(2, 30, 40)],
               d4h: [duty(10, 18, type: :on, note: "Cover"), duty(50, 60, type: :on)],
               was: [duty(10, 18, type: :on), duty(30, 40, type: :on)],
               send?: false
             ) ==
               %{
                 @nothing
                 | update: %{1 => %{note: "Cover"}},
                   insert: [{{50, 60}, nil}],
                   delete: [2]
               }
    end
  end

  test "one of each together: a one-off cut short and a weekly day deleted in D4H" do
    aways = [away(1, ~D[2027-01-10], ~D[2027-01-20])]
    # A one-off beside a Friday, the Friday after, and January 10 to 20.
    times = [once(1, 18, 30, note: "Skiing"), weekly(2, days: [5, 6])]
    was = [duty(10, 30), duty(34, 42), duty(178, 186), duty(202, 210), duty(216, 480)]
    d4h = [duty(10, 24, updated_at: h(-1)), duty(34, 42), duty(202, 210), duty(216, 480)]

    assert plan(times, aways: aways, d4h: d4h, was: was) ==
             %{
               @nothing
               | update: %{
                   1 => %{hours: {18, 24}},
                   2 => %{skipped_on: [~D[2027-01-08]]}
                 }
             }
  end

  ## With the database and a D4H that behaves as it did when its writes were tried

  defp team_in_d4h(rows \\ fn _member -> [] end) do
    team =
      %{d4h_access_key: "key", timezone: @timezone}
      |> team_fixture()
      |> Ecto.Changeset.change(on_call_enabled: true, d4h_on_call: true)
      |> Repo.update!()

    member = member_fixture(team, %{name: "Quinn Laval"})
    d4h = member |> rows.() |> DutyStub.start()
    DutyStub.stub(d4h)
    %{team: team, member: member, d4h: d4h, user: user_fixture()}
  end

  # The sync's look at every member, with D4H's list read or as it was last time.
  defp sync(%{team: team} = ctx, read? \\ true, now \\ @now) do
    team = Repo.reload!(team)

    duties = if read?, do: read(team)
    if read?, do: DutyStub.requests(ctx.d4h)
    MatchOffCall.all(team, duties, now)
    sent(ctx)
  end

  defp read(team) do
    {:ok, duties} = team |> D4H.build_context_from_team() |> D4H.fetch_duties(@now)
    duties
  end

  # What went to D4H since the last look, in hours from `@now`.
  defp sent(ctx) do
    for json <- DutyStub.writes(ctx.d4h),
        do: {json["type"], {hour(json["startsAt"]), hour(json["endsAt"])}}
  end

  defp hour(iso) do
    {:ok, at, 0} = DateTime.from_iso8601(iso)
    DateTime.diff(at, @now, :hour)
  end

  defp in_d4h(ctx) do
    for {from, to} <- DutyStub.hours(ctx.d4h, ctx.member),
        do: {DateTime.diff(from, @now, :hour), DateTime.diff(to, @now, :hour)}
  end

  defp add(ctx, from, to, note \\ nil) do
    fields = %{starts_at: h(from), ends_at: h(to), note: note}

    {:ok, time} =
      AddOffCallTime.call(ctx.team, ctx.member.id, fields, :team_admin, ctx.user, @now)

    time
  end

  defp times(ctx) do
    ctx.team
    |> Repo.reload!()
    |> OffCallTime.open_for_member(ctx.member, @now)
    |> Enum.map(fn
      %{days: nil} = time -> {hours(time), time.note}
      weekly -> {weekly.days, weekly.skipped_on}
    end)
  end

  defp waiting(ctx, now \\ @now) do
    team = Repo.reload!(ctx.team)
    times = OffCallTime.open_for_member(team, ctx.member, now)
    periods = MemberAwayPeriod.for_member(ctx.member)
    last = D4HOffCallList.for_member(team, ctx.member)
    waiting = MatchOffCall.waiting(team, ctx.member, times, periods, last, now)

    %{
      times: MapSet.size(waiting.times),
      periods: MapSet.size(waiting.periods),
      still: Enum.map(waiting.still, &hours/1)
    }
  end

  @matches %{times: 0, periods: 0, still: []}

  defp on_call(ctx) do
    team = Repo.reload!(ctx.team)
    times = OffCallTime.open_for_member(team, ctx.member, @now)
    OnCall.of(team, ctx.member, times, MemberAwayPeriod.for_member(ctx.member), @now)
  end

  # Someone moves the only time D4H has for the hours, in D4H's app, with `at` its date.
  defp move_in_d4h(ctx, {from, to}, attrs) do
    moved = fn row ->
      if {hour(row["startsAt"]), hour(row["endsAt"])} == {from, to},
        do: Map.merge(row, attrs),
        else: row
    end

    DutyStub.change(ctx.d4h, fn rows -> Enum.map(rows, moved) end)
  end

  # D4H's times for hours 10 to 20 become one for each of `changes`, `at` their date.
  defp change_in_d4h(ctx, changes, at) do
    DutyStub.change(ctx.d4h, fn _rows ->
      for change <- changes,
          do: DutyStub.duty(77, ctx.member, h(10), h(20), Map.put(change, "updatedAt", iso(at)))
    end)
  end

  defp note_while_down(ctx, time, now) do
    DutyStub.fail(ctx.d4h, :down)
    note = %{note: "Whistler"}
    {:ok, _time} = ChangeOffCallTime.call(ctx.team, time.id, note, :team_admin, ctx.user, now)
    DutyStub.fail(ctx.d4h, :none)
    sent(ctx)
  end

  defp iso(hours), do: hours |> h() |> DateTime.to_iso8601()
  defp soon, do: DateTime.utc_now() |> DateTime.add(1, :minute) |> DateTime.to_iso8601()

  test "a one-off, a weekly time, and an away period, with one cut short and one day deleted in D4H" do
    ctx = team_in_d4h()
    add(ctx, 60, 70, "Skiing")

    fields = %{
      days: [5],
      start_time: ~T[10:00:00],
      finish_time: ~T[18:00:00],
      last_on: ~D[2027-03-26]
    }

    AddOffCallTime.call(ctx.team, ctx.member.id, fields, :team_admin, ctx.user, @now)

    {:ok, period} =
      AddAwayPeriod.call(
        ctx.team,
        ctx.member.id,
        ctx.user,
        %{starts_on: ~D[2027-01-05], ends_on: ~D[2027-01-06], reason: "Surgery"},
        @now
      )

    assert in_d4h(ctx) == [{10, 18}, {60, 70}, {96, 144}, {178, 186}]
    assert sync(ctx) == []

    move_in_d4h(ctx, {60, 70}, %{"endsAt" => iso(65), "updatedAt" => soon()})
    DutyStub.change(ctx.d4h, fn rows -> Enum.reject(rows, &(hour(&1["startsAt"]) == 178)) end)

    assert sync(ctx) == []
    assert times(ctx) == [{{60, 65}, "Skiing"}, {[5], [~D[2027-01-08]]}]
    assert Repo.reload!(period) == period
    assert in_d4h(ctx) == [{10, 18}, {60, 65}, {96, 144}]
    assert sync(ctx) == []
  end

  describe "with D4H down" do
    test "a time is saved once, and the next sync sends it" do
      ctx = team_in_d4h()
      DutyStub.fail(ctx.d4h, :down)
      add(ctx, 10, 20, "Skiing")
      assert times(ctx) == [{{10, 20}, "Skiing"}]
      assert waiting(ctx) == %{@matches | times: 1}
      # Only the read was tried: a write could not have known what to send.
      assert sent(ctx) == []

      DutyStub.fail(ctx.d4h, :none)
      assert sync(ctx, false) == [{"OFF", {10, 20}}]
      assert waiting(ctx) == @matches
      assert sync(ctx, false) == []
      assert times(ctx) == [{{10, 20}, "Skiing"}]
    end

    test "a note saved then stays over an older one in D4H, and a later change there wins" do
      for later <- [[], [%{"notes" => "Work"}]] do
        ctx = team_in_d4h()
        time = add(ctx, 10, 20, "Skiing")
        move_in_d4h(ctx, {10, 20}, %{"notes" => "Home", "updatedAt" => iso(1)})
        note_while_down(ctx, time, h(2))

        assert sync(ctx, true, h(3)) == []
        assert times(ctx) == [{{10, 20}, "Whistler"}]

        change_in_d4h(ctx, later, 4)
        assert sync(ctx, true, h(5)) == []
        assert times(ctx) == for(%{"notes" => note} <- later, do: {{10, 20}, note})
      end
    end

    test "a note saved then brings back a time D4H deleted before the next sync, and never after" do
      ctx = team_in_d4h()
      time = add(ctx, 10, 20, "Skiing")
      note_while_down(ctx, time, h(1))
      change_in_d4h(ctx, [], 0)
      assert sync(ctx, true, h(2)) == [{"OFF", {10, 20}}]
      assert times(ctx) == [{{10, 20}, "Whistler"}]

      note_while_down(ctx, time, h(3))
      # The list has not moved, and the sync after it still reads theirs once.
      assert sync(ctx, false, h(4)) == []
      change_in_d4h(ctx, [], 5)
      assert sync(ctx, true, h(6)) == []
      assert times(ctx) == []
    end

    test "a sync that started before a note was saved then, and reads D4H after, settles it" do
      ctx = team_in_d4h()
      time = add(ctx, 10, 20, "Skiing")
      note_while_down(ctx, time, h(2))
      assert sync(ctx, true, h(1)) == []

      change_in_d4h(ctx, [], 3)
      assert sync(ctx, true, h(4)) == []
      assert times(ctx) == []
    end

    test "an away period to come is saved, and says so" do
      ctx = team_in_d4h()
      DutyStub.fail(ctx.d4h, :down)
      params = %{starts_on: ~D[2027-01-05], ends_on: ~D[2027-01-06], reason: "Surgery"}
      {:ok, _period} = AddAwayPeriod.call(ctx.team, ctx.member.id, ctx.user, params, @now)
      assert waiting(ctx) == %{@matches | periods: 1}

      DutyStub.fail(ctx.d4h, :none)
      assert sync(ctx) == [{"OFF", {96, 144}}]
      assert waiting(ctx) == @matches
    end

    test "End off call, a delete, and ending or deleting an away period put them on call here" do
      away = %{starts_on: ~D[2026-12-28], ends_on: ~D[2027-01-03], reason: "Surgery"}
      add_away = fn ctx -> AddAwayPeriod.call(ctx.team, ctx.member.id, ctx.user, away, @now) end
      now = @now

      for {make, undo, left} <- [
            {&add(&1, -5, 20), &EndOffCall.call(&1.team, &1.member.id, :team_admin, &1.user, now),
             {0, 20}},
            {&add(&1, -5, 20),
             &ChangeOffCallTime.delete(&1.team, &2.id, :team_admin, &1.user, now), {0, 20}},
            {&elem(add_away.(&1), 1), &EndAwayPeriod.call(&1.team, &2.id, &1.user, now), {0, 72}},
            {&elem(add_away.(&1), 1), &DeleteAwayPeriod.call(&1.team, &2.id, &1.user, now),
             {0, 72}}
          ] do
        ctx = team_in_d4h()
        made = make.(ctx)
        refute on_call(ctx).on?
        assert in_d4h(ctx) == [left]

        DutyStub.fail(ctx.d4h, :down)
        assert {:ok, _done} = if(is_function(undo, 1), do: undo.(ctx), else: undo.(ctx, made))
        sent(ctx)
        assert %OnCall{on?: true, away?: false} = on_call(ctx)
        assert waiting(ctx) == %{@matches | still: [left]}
        # Two hours later, those two are over in D4H as well.
        {_from, to} = left
        assert waiting(ctx, h(2)) == %{@matches | still: [{2, to}]}

        DutyStub.fail(ctx.d4h, :none)
        assert sync(ctx, false) == [{"ON", left}]
        assert in_d4h(ctx) == []
        assert waiting(ctx) == @matches
        assert OffCallTime |> Repo.all() |> Enum.all?(&is_nil(&1.removed_at))
        assert sync(ctx, false) == []
      end
    end

    test "a weekly time that covers now keeps them off call when the other time ends" do
      ctx = team_in_d4h()

      weekly_off_call_time_fixture(ctx.member, %{
        days: [5],
        start_time: ~T[00:00:00],
        finish_time: ~T[08:00:00],
        last_on: ~D[2027-03-26]
      })

      time = add(ctx, -5, 20)
      DutyStub.fail(ctx.d4h, :down)
      {:ok, _time} = ChangeOffCallTime.delete(ctx.team, time.id, :team_admin, ctx.user, @now)

      refute on_call(ctx).on?
      assert waiting(ctx).still == [{8, 20}]
    end
  end

  describe "what goes to D4H" do
    test "never holds the note or the reason, and a sync's set has no user" do
      ctx = team_in_d4h()
      add(ctx, 10, 20, "Skiing")
      away_period_fixture(ctx.member, ~D[2027-01-05], ~D[2027-01-06], %{reason: "Surgery"})

      [mine] = DutyStub.writes(ctx.d4h)

      assert mine == %{
               "type" => "OFF",
               "memberId" => ctx.member.d4h_member_id,
               "startsAt" => "2027-01-01T17:00:00Z",
               "endsAt" => "2027-01-02T03:00:00Z"
             }

      MatchOffCall.all(ctx.team, nil, @now)
      assert [theirs] = DutyStub.writes(ctx.d4h)
      assert Map.keys(theirs) == ~w(endsAt memberId startsAt type)

      assert [%{source: :on_call} = by_person, by_sync] =
               ChangeSet |> order_by(:id) |> preload(:rows) |> Repo.all()

      assert by_person.applied_by_user_id == ctx.user.id
      assert by_sync.applied_by_user_id == nil
      assert by_sync.proposed_by_user_id == nil

      for set <- [by_person, by_sync], row <- set.rows do
        assert row.status == :applied
        refute inspect(Map.from_struct(row), structs: false) =~ ~r/Skiing|Surgery|notes/
      end
    end

    test "nothing for a member D4H starts off call, a retired member, or one not a person" do
      for attrs <- [%{starts_off_call: true}, %{d4h_status: "RETIRED"}, %{not_a_person: true}] do
        ctx = team_in_d4h()
        member = member_fixture(ctx.team, attrs)
        away_period_fixture(member, ~D[2027-01-05], ~D[2027-01-06])
        off_call_time_fixture(member, %{starts_at: h(10), ends_at: h(20)})
        assert sync(%{ctx | member: member}) == []
        assert waiting(%{ctx | member: member}) == @matches
        assert DutyStub.rows(ctx.d4h) == []
      end
    end

    test "nothing with a key that can only read, and no row for each try" do
      ctx = team_in_d4h()

      ctx.team
      |> Ecto.Changeset.change(d4h_permissions: %{"Duty" => %{"READ" => true, "CREATE" => false}})
      |> Repo.update!()

      add(ctx, 10, 20)
      assert sync(ctx) == []
      assert sync(ctx) == []
      assert Repo.aggregate(ChangeSetRow, :count) == 0
      assert waiting(ctx) == %{@matches | times: 1}
    end

    test "nothing with the switch off, or for SAR Duty Records" do
      for change <- [
            [on_call_enabled: false],
            [d4h_on_call: false],
            [d4h_on_call: nil],
            [d4h_api_host: D4H.records_host()]
          ] do
        ctx = team_in_d4h()
        ctx.team |> Ecto.Changeset.change(change) |> Repo.update!()
        away = %{starts_on: ~D[2027-01-05], ends_on: ~D[2027-01-06], reason: "Surgery"}
        {:ok, period} = AddAwayPeriod.call(ctx.team, ctx.member.id, ctx.user, away, @now)
        {:ok, _period} = DeleteAwayPeriod.call(ctx.team, period.id, ctx.user, @now)
        assert DutyStub.requests(ctx.d4h) == []
      end
    end

    test "a stretch someone changed in D4H between two writes is left for the next sync" do
      ctx = team_in_d4h()
      time = add(ctx, 10, 12)
      sent(ctx)
      test = self()

      # Deletes the time in D4H's app as soon as the first write lands.
      Req.Test.stub(App.Adapter.D4H, fn conn ->
        conn = DutyStub.serve(ctx.d4h, conn)

        if conn.method == "POST" do
          send(test, :wrote)
          DutyStub.change(ctx.d4h, fn _rows -> [] end)
        end

        conn
      end)

      {:ok, _time} =
        ChangeOffCallTime.call(
          ctx.team,
          time.id,
          %{starts_at: h(11), ends_at: h(13)},
          :team_admin,
          ctx.user,
          @now
        )

      assert_received :wrote
      refute_received :wrote

      assert [:applied, :skipped] =
               ChangeSetRow
               |> order_by(:id)
               |> Repo.all()
               |> Enum.map(& &1.status)
               |> Enum.take(-2)
    end

    test "nothing more once On call is switched off, before the first write or between two" do
      switch_off = fn team ->
        team |> Ecto.Changeset.change(on_call_enabled: false) |> Repo.update!()
      end

      for {method, sent} <- [{"GET", []}, {"POST", [{"OFF", {12, 13}}]}] do
        ctx = team_in_d4h()
        time = add(ctx, 10, 12)
        sent(ctx)

        # A team admin does it while D4H answers the first request of the kind.
        Req.Test.stub(App.Adapter.D4H, fn conn ->
          if conn.method == method, do: ctx.team |> Repo.reload!() |> switch_off.()
          DutyStub.serve(ctx.d4h, conn)
        end)

        moved = %{starts_at: h(11), ends_at: h(13)}

        {:ok, _time} =
          ChangeOffCallTime.call(ctx.team, time.id, moved, :team_admin, ctx.user, @now)

        assert sent(ctx) == sent
        assert times(ctx) == [{{11, 13}, nil}]
      end
    end
  end

  describe "on call turned on and off in D4H" do
    test "on sends everything still to come once" do
      ctx = team_in_d4h()
      ctx.team |> Ecto.Changeset.change(d4h_on_call: false) |> Repo.update!()
      add(ctx, 10, 20)
      away_period_fixture(ctx.member, ~D[2027-01-05], ~D[2027-01-06])
      assert DutyStub.requests(ctx.d4h) == []

      ctx.team |> Repo.reload!() |> Ecto.Changeset.change(d4h_on_call: true) |> Repo.update!()
      assert sync(ctx) == [{"OFF", {10, 20}}, {"OFF", {96, 144}}]
      assert sync(ctx) == []
    end

    test "off and on again loses no time here, and says nothing about D4H while it is off" do
      ctx = team_in_d4h()
      add(ctx, 10, 20, "Skiing")
      sent(ctx)

      DutyStub.fail(ctx.d4h, :module_off)
      add(ctx, 30, 40)
      assert Repo.reload!(ctx.team).d4h_on_call == false
      assert length(times(ctx)) == 2
      assert waiting(ctx) == @matches

      # D4H dropped its times while its on call was off.
      DutyStub.fail(ctx.d4h, :none)
      DutyStub.change(ctx.d4h, fn _rows -> [] end)
      ctx.team |> Repo.reload!() |> Ecto.Changeset.change(d4h_on_call: true) |> Repo.update!()

      assert sync(ctx) == [{"OFF", {10, 20}}, {"OFF", {30, 40}}]
      assert times(ctx) == [{{10, 20}, "Skiing"}, {{30, 40}, nil}]
      # From then on a time deleted there is deleted here.
      DutyStub.change(ctx.d4h, fn _rows -> [] end)
      assert sync(ctx) == []
      assert times(ctx) == []
    end

    test "while it is off, a member D4H had start off call can add off call time" do
      ctx = team_in_d4h()
      ctx.member |> Ecto.Changeset.change(starts_off_call: true) |> Repo.update!()
      fields = %{starts_at: h(-1), ends_at: h(10)}

      add = fn ->
        AddOffCallTime.call(ctx.team, ctx.member.id, fields, :team_admin, ctx.user, @now)
      end

      assert add.() == {:error, :not_theirs}
      team = ctx.team |> Ecto.Changeset.change(d4h_on_call: false) |> Repo.update!()
      member = Repo.reload!(ctx.member)
      assert OnCall.of(team, member, [], [], @now).on?
      assert {:ok, _time} = add.()
      refute on_call(%{ctx | member: member}).on?
    end
  end

  describe "the member's lock" do
    # Holds the member's lock until told to let go.
    defp hold(member) do
      test = self()

      task =
        Task.async(fn ->
          App.Lock.run("off_call:#{member.id}", fn ->
            send(test, :held)
            receive do: (:let_go -> :ok)
          end)
        end)

      assert_receive :held
      task
    end

    test "a save, an away period's end, and the sync wait for it, and others do not" do
      ctx = team_in_d4h()
      time = add(ctx, 10, 20)
      period = away_period_fixture(ctx.member, ~D[2026-12-28], ~D[2027-01-03])
      other = member_fixture(ctx.team)
      sent(ctx)
      holder = hold(ctx.member)

      change = %{ends_at: h(15), starts_at: h(10)}

      waiting =
        for fun <- [
              fn ->
                ChangeOffCallTime.call(ctx.team, time.id, change, :team_admin, ctx.user, @now)
              end,
              fn -> EndAwayPeriod.call(ctx.team, period.id, ctx.user, @now) end,
              fn -> MatchOffCall.all(ctx.team, nil, @now) end
            ],
            do: Task.async(fun)

      # Nobody waits for another member's.
      add(%{ctx | member: other}, 10, 20)
      Process.sleep(50)
      assert Enum.map(waiting, &Task.yield(&1, 0)) == [nil, nil, nil]
      assert Repo.reload!(period).ends_on == ~D[2027-01-03]
      assert Repo.reload!(time).ends_at == h(20)

      send(holder.pid, :let_go)
      Task.await(holder)
      assert [{:ok, _time}, {:ok, _period}, :ok] = Task.await_many(waiting, 30_000)

      assert sync(ctx) == []
      assert in_d4h(ctx) == [{10, 15}]
      assert times(ctx) == [{{10, 15}, nil}]
    end

    test "a time deleted here while a change to it waited stays deleted" do
      ctx = team_in_d4h()
      time = add(ctx, 10, 20)
      sent(ctx)
      holder = hold(ctx.member)

      note = %{note: "Whistler"}

      waiting = [
        Task.async(fn ->
          ChangeOffCallTime.call(ctx.team, time.id, note, :team_admin, ctx.user, @now)
        end),
        Task.async(fn ->
          ChangeOffCallTime.delete(ctx.team, time.id, :team_admin, ctx.user, @now)
        end)
      ]

      Process.sleep(50)
      Repo.delete!(time)
      send(holder.pid, :let_go)
      Task.await(holder)

      assert Task.await_many(waiting) == [:gone, :gone]
      assert DutyStub.requests(ctx.d4h) == []
      assert Repo.all(OffCallTime) == []
    end
  end

  describe "a save after a change in D4H, before any sync" do
    test "takes D4H's change first, and then wins over it" do
      ctx = team_in_d4h()
      time = add(ctx, 10, 20, "Skiing")
      move_in_d4h(ctx, {10, 20}, %{"endsAt" => iso(30), "notes" => "Home", "updatedAt" => soon()})
      save = &ChangeOffCallTime.call(ctx.team, time.id, &1, :team_admin, ctx.user, @now)

      # Only the note: D4H's hours are kept, though the form had the old ones.
      {:ok, _time} = save.(%{note: "Whistler"})
      assert times(ctx) == [{{10, 30}, "Whistler"}]
      assert in_d4h(ctx) == [{10, 30}]

      {:ok, _time} = save.(%{starts_at: h(10), ends_at: h(15)})
      assert times(ctx) == [{{10, 15}, "Whistler"}]
      assert in_d4h(ctx) == [{10, 15}]
      assert sync(ctx) == []
      assert times(ctx) == [{{10, 15}, "Whistler"}]
    end

    test "wins over D4H's new note too" do
      ctx = team_in_d4h()
      time = add(ctx, 10, 20, "Skiing")
      move_in_d4h(ctx, {10, 20}, %{"notes" => "Home", "updatedAt" => soon()})

      {:ok, _time} =
        ChangeOffCallTime.call(
          ctx.team,
          time.id,
          %{note: "Whistler"},
          :team_admin,
          ctx.user,
          @now
        )

      assert times(ctx) == [{{10, 20}, "Whistler"}]
      assert sync(ctx) == []
      assert times(ctx) == [{{10, 20}, "Whistler"}]
    end

    test "is older than what D4H changes after it, also when a slower sync reads D4H next" do
      ctx = team_in_d4h()
      time = add(ctx, 10, 20, "Skiing")
      note = %{note: "Whistler"}
      {:ok, _time} = ChangeOffCallTime.call(ctx.team, time.id, note, :team_admin, ctx.user, h(2))

      # It started before that save.
      move_in_d4h(ctx, {10, 20}, %{"notes" => "Home", "updatedAt" => iso(3)})
      assert sync(ctx, true, h(1)) == []
      DutyStub.change(ctx.d4h, fn _rows -> [] end)
      assert sync(ctx, true, h(4)) == []
      assert times(ctx) == []
    end

    test "brings back a time D4H deleted" do
      ctx = team_in_d4h()
      time = add(ctx, 10, 20, "Skiing")
      DutyStub.change(ctx.d4h, fn _rows -> [] end)

      {:ok, _time} =
        ChangeOffCallTime.call(
          ctx.team,
          time.id,
          %{note: "Whistler"},
          :team_admin,
          ctx.user,
          @now
        )

      assert times(ctx) == [{{10, 20}, "Whistler"}]
      assert in_d4h(ctx) == [{10, 20}]
    end
  end

  test "a repeat's day joined to a time beside it goes back to itself when that time ends" do
    ctx =
      team_in_d4h(fn member ->
        for {id, from} <- [{1, 10}, {2, 34}],
            do: DutyStub.duty(id, member, h(from), h(from + 8), %{"parent" => %{"id" => 1}})
      end)

    assert sync(ctx) == []
    time = add(ctx, 18, 25)
    assert in_d4h(ctx) == [{10, 25}, {34, 42}]
    # The day left its repeat in D4H, whose first day is the next one now.
    assert [2] = for(%{"parent" => %{"id" => id}} <- DutyStub.rows(ctx.d4h), do: id)
    assert [2, 2] = for(%{d4h_repeat_id: id} when id != nil <- Repo.all(OffCallTime), do: id)

    {:ok, _time} = ChangeOffCallTime.delete(ctx.team, time.id, :team_admin, ctx.user, @now)
    assert in_d4h(ctx) == [{10, 18}, {34, 42}]
    assert times(ctx) == [{{10, 18}, nil}, {{34, 42}, nil}]
    assert ctx |> sync() |> Enum.reject(&match?({"OFF", {18, 25}}, &1)) == []
  end
end
