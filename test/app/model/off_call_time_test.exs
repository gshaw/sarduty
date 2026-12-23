defmodule App.Model.OffCallTimeTest do
  use App.DataCase

  import App.DataFixtures

  alias App.Model.OffCallTime

  # Toronto still changes its clocks: ahead on Sunday, Mar 14, 2027 at 02:00, and back on
  # Sunday, Nov 7, 2027.
  @zone "America/Toronto"

  defp weekly(attrs) do
    struct!(
      %OffCallTime{
        type: :off,
        days: [1, 2, 3, 4, 5, 6, 7],
        start_time: ~T[07:00:00],
        finish_time: ~T[16:00:00],
        last_on: ~D[2027-03-15]
      },
      attrs
    )
  end

  defp spans(time, now) do
    for stretch <- OffCallTime.stretches(time, @zone, now),
        do: {stretch.on, stretch.starts_at, stretch.ends_at}
  end

  describe "a weekly time" do
    test "keeps its clock times across a daylight saving change" do
      assert spans(weekly(%{}), ~U[2027-03-13 05:00:00Z]) == [
               {~D[2027-03-13], ~U[2027-03-13 12:00:00Z], ~U[2027-03-13 21:00:00Z]},
               {~D[2027-03-14], ~U[2027-03-14 11:00:00Z], ~U[2027-03-14 20:00:00Z]},
               {~D[2027-03-15], ~U[2027-03-15 11:00:00Z], ~U[2027-03-15 20:00:00Z]}
             ]

      nights = weekly(%{start_time: ~T[22:00:00], finish_time: ~T[06:00:00]})

      # The night the clocks go ahead is an hour shorter.
      assert [_, {~D[2027-03-13], ~U[2027-03-14 03:00:00Z], ~U[2027-03-14 10:00:00Z]} | _] =
               spans(nights, ~U[2027-03-13 05:00:00Z])
    end

    test "runs past midnight when it finishes at or before it starts" do
      night = weekly(%{days: [5], start_time: ~T[18:00:00], finish_time: ~T[07:00:00]})

      assert spans(night, ~U[2027-03-10 17:00:00Z]) == [
               {~D[2027-03-12], ~U[2027-03-12 23:00:00Z], ~U[2027-03-13 12:00:00Z]}
             ]

      whole_day = %{night | finish_time: ~T[18:00:00]}
      assert [{_, starts_at, ends_at}] = spans(whole_day, ~U[2027-03-10 17:00:00Z])
      assert DateTime.diff(ends_at, starts_at, :hour) == 24
    end

    test "has its last time on its last day, and a night then runs to its finish" do
      friday = weekly(%{days: [5], start_time: ~T[18:00:00], finish_time: ~T[07:00:00]})
      friday = %{friday | last_on: ~D[2027-03-12]}

      assert [{~D[2027-03-12], _, ends_at}] = spans(friday, ~U[2027-03-12 17:00:00Z])
      assert ends_at == ~U[2027-03-13 12:00:00Z]

      # Saturday at 06:59 it still runs, and at 07:00 it is over.
      assert [_] = spans(friday, ~U[2027-03-13 11:59:00Z])
      assert spans(friday, ~U[2027-03-13 12:00:00Z]) == []

      assert spans(%{friday | last_on: ~D[2027-03-11]}, ~U[2027-03-10 17:00:00Z]) == []
    end

    test "leaves out the days ended or changed by themselves" do
      time = weekly(%{skipped_on: [~D[2027-03-14]]})

      assert [~D[2027-03-13], ~D[2027-03-15]] =
               for({on, _, _} <- spans(time, ~U[2027-03-13 05:00:00Z]), do: on)
    end

    test "with a mistyped year stops after 5" do
      years = weekly(%{days: [1], last_on: ~D[3027-03-15]})
      assert length(spans(years, ~U[2027-03-13 05:00:00Z])) in 255..265
    end
  end

  test "open times are not over, not removed here, and the team's own" do
    team = team_fixture(%{timezone: @zone})
    member = member_fixture(team)
    now = ~U[2027-03-13 11:00:00Z]
    in_hours = &DateTime.add(now, &1, :hour)

    # The last night started yesterday and runs until 07:00 today, 12:00Z.
    night =
      weekly_off_call_time_fixture(member, %{
        start_time: ~T[18:00:00],
        finish_time: ~T[07:00:00],
        last_on: ~D[2027-03-12]
      })

    coming = off_call_time_fixture(member, %{starts_at: in_hours.(5), ends_at: in_hours.(9)})
    running = off_call_time_fixture(member, %{starts_at: in_hours.(-1), ends_at: in_hours.(1)})
    off_call_time_fixture(member, %{starts_at: in_hours.(-9), ends_at: now})
    weekly_off_call_time_fixture(member, %{last_on: ~D[2027-03-11]})

    removed =
      off_call_time_fixture(member, %{
        starts_at: in_hours.(1),
        ends_at: in_hours.(2),
        removed_at: DateTime.utc_now(:second)
      })

    off_call_time_fixture(member_fixture(team_fixture()), %{ends_at: in_hours.(3)})

    ids = fn times -> Enum.map(times, & &1.id) end

    assert team |> OffCallTime.open_for_member(member, now) |> ids.() == [
             running.id,
             coming.id,
             night.id
           ]

    assert %{} = by_member = OffCallTime.open_by_member(team, now)
    assert Map.keys(by_member) == [member.id]

    kept = team |> OffCallTime.kept_query(now) |> App.Repo.all()
    assert removed.id in ids.(kept)
  end

  # Two versions run at once during a deploy. Goes with the table `off_call_times`.
  test "the release before this one, still copying D4H's list, changes none of them" do
    team = team_fixture()
    member = member_fixture(team)
    time = off_call_time_fixture(member)
    now = DateTime.utc_now()

    copy = %{
      team_id: team.id,
      member_id: member.id,
      type: "off",
      starts_at: time.starts_at,
      ends_at: time.ends_at,
      d4h_duty_id: 77,
      inserted_at: now,
      updated_at: now
    }

    App.Repo.insert_all("off_call_times", [copy],
      on_conflict: {:replace, [:ends_at]},
      conflict_target: [:team_id, :d4h_duty_id]
    )

    # A D4H with no times has it delete every one.
    assert team |> OffCallTime.open_for_member(member, time.starts_at) |> Enum.map(& &1.id) ==
             [time.id]

    App.Repo.delete_all("off_call_times")
    assert OffCallTime.find(team, time.id)
  end

  test "found by id only on its own team, and not once removed or in a D4H repeat" do
    team = team_fixture()
    member = member_fixture(team)
    time = off_call_time_fixture(member)

    assert OffCallTime.find(team, time.id).id == time.id
    assert OffCallTime.find(team_fixture(), time.id) == nil

    for attrs <- [%{d4h_repeat_id: 4}, %{removed_at: DateTime.utc_now(:second)}, %{type: :on}],
        do: assert(OffCallTime.find(team, off_call_time_fixture(member, attrs).id) == nil)
  end
end
