defmodule App.ViewData.ActivityCalendarTest do
  use ExUnit.Case, async: true

  alias App.Model.Activity
  alias App.ViewData.ActivityCalendar

  @zone "America/Vancouver"
  @today ~D[2026-12-15]

  defp activity(id, started_at, finished_at),
    do: %Activity{id: id, started_at: utc(started_at), finished_at: utc(finished_at)}

  defp utc(naive),
    do: naive |> DateTime.from_naive!(@zone) |> DateTime.shift_zone!("Etc/UTC")

  # The days with something on, as {day, [id for a first day, {:later, id} for the rest]}.
  defp days(activities, month) do
    for day <- month |> weeks(activities) |> List.flatten(), day.entries != [] do
      {day.date.day,
       Enum.map(day.entries, &if(&1.first?, do: &1.activity.id, else: {:later, &1.activity.id}))}
    end
  end

  defp weeks(month, activities \\ []),
    do: ActivityCalendar.weeks(activities, month, @today, @zone)

  describe "an activity's days" do
    test "under 24 hours is only the day it starts, even past midnight" do
      search = activity(1, ~N[2027-01-13 20:00:00], ~N[2027-01-14 03:30:00])
      assert days([search], ~D[2027-01-01]) == [{13, [1]}]
    end

    test "an 8-day class is its first day, then 7 later days" do
      class = activity(1, ~N[2027-01-04 18:00:00], ~N[2027-01-11 21:00:00])

      assert days([class], ~D[2027-01-01]) ==
               [{4, [1]} | for(day <- 5..11, do: {day, [{:later, 1}]})]
    end

    test "a Saturday and Sunday training is in both weeks" do
      training = activity(1, ~N[2027-01-09 09:00:00], ~N[2027-01-10 16:00:00])
      [_first, saturdays, sundays | _weeks] = weeks(~D[2027-01-01], [training])

      assert %{entries: [%{first?: true}]} = List.last(saturdays)
      assert %{entries: [%{first?: false}]} = hd(sundays)
    end

    test "24 hours is 2 days, and midnight to midnight 1" do
      long = activity(1, ~N[2026-12-08 09:00:00], ~N[2026-12-09 09:00:00])
      day = activity(2, ~N[2026-12-20 00:00:00], ~N[2026-12-21 00:00:00])

      assert days([long, day], ~D[2026-12-01]) == [{8, [1]}, {9, [{:later, 1}]}, {20, [2]}]
    end

    test "one from last month is later days from the 1st, and one into the next stops at the end" do
      into = activity(1, ~N[2026-11-29 09:00:00], ~N[2026-12-02 12:00:00])
      out = activity(2, ~N[2026-12-30 09:00:00], ~N[2027-01-02 12:00:00])

      assert days([into, out], ~D[2026-12-01]) ==
               [{1, [{:later, 1}]}, {2, [{:later, 1}]}, {30, [2]}, {31, [{:later, 2}]}]
    end
  end

  test "a day goes by start, then id, so a long one's later day is first" do
    long = activity(9, ~N[2026-12-11 09:00:00], ~N[2026-12-12 17:00:00])
    second = activity(3, ~N[2026-12-12 07:30:00], ~N[2026-12-12 09:00:00])
    first = activity(2, ~N[2026-12-12 07:30:00], ~N[2026-12-12 19:00:00])

    assert {12, [{:later, 9}, 2, 3]} in days([second, long, first], ~D[2026-12-01])
  end

  test "a month has the weeks it touches, 4 to 6, from Sunday" do
    assert length(weeks(~D[2026-02-01])) == 4
    assert length(weeks(~D[2026-12-01])) == 5
    assert length(weeks(~D[2027-01-01])) == 6

    assert [[%{date: ~D[2026-11-29]} | _days] | _weeks] = weeks(~D[2026-12-01])
  end

  test "days outside the month hold nothing, even with something on" do
    before = activity(1, ~N[2026-11-30 09:00:00], ~N[2026-11-30 12:00:00])

    assert [[_sunday, %{date: ~D[2026-11-30], in_month?: false, entries: []} | _days] | _weeks] =
             weeks(~D[2026-12-01], [before])
  end

  test "only today is marked, and only on its own month" do
    assert [%{date: @today}] =
             ~D[2026-12-01] |> weeks() |> List.flatten() |> Enum.filter(& &1.today?)

    edge = ActivityCalendar.weeks([], ~D[2027-01-01], ~D[2026-12-31], @zone)
    refute edge |> List.flatten() |> Enum.any?(& &1.today?)
  end
end
