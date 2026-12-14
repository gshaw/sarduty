defmodule App.Operation.CountTaxCreditHoursTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias App.Operation.CountTaxCreditHours

  @primary ["Primary Hours"]
  @secondary ["Secondary Hours"]
  @timezone "America/Vancouver"
  @hours_tags %{primary: "Primary Hours", secondary: "Secondary Hours"}

  defp row(started_at, finished_at, tags, attrs \\ %{}) do
    duration =
      if started_at && finished_at, do: div(DateTime.diff(finished_at, started_at), 60), else: 0

    Map.merge(
      %{
        member_id: 1,
        started_at: started_at,
        finished_at: finished_at,
        duration_in_minutes: duration,
        tags: tags,
        logged: false
      },
      attrs
    )
  end

  # A chore row of `hours`, from 00:00 on October 1 in Vancouver, as BuildChoreEvent
  # sends every chore row.
  defp chore(hours, tags \\ @primary) do
    start = ~U[2026-10-01 07:00:00Z]
    row(start, DateTime.add(start, hours * 3600), tags, %{logged: true})
  end

  defp hours(rows, year \\ 2025, member_id \\ 1) do
    rows
    |> CountTaxCreditHours.count(year, @timezone, @hours_tags)
    |> CountTaxCreditHours.get(member_id)
  end

  defp minutes(rows, year \\ 2025) do
    %{primary_minutes: primary, secondary_minutes: secondary} = hours(rows, year)
    {primary, secondary}
  end

  test "a member with no rows has no hours" do
    assert hours([]) == %{primary_minutes: 0, secondary_minutes: 0, total_minutes: 0}
  end

  test "adds primary and secondary into the total" do
    rows = [
      row(~U[2025-03-01 17:00:00Z], ~U[2025-03-01 20:00:00Z], @primary),
      row(~U[2025-03-02 17:00:00Z], ~U[2025-03-02 18:30:00Z], @secondary)
    ]

    assert hours(rows) == %{primary_minutes: 180, secondary_minutes: 90, total_minutes: 270}
  end

  test "a multi-day shift on one activity counts every day" do
    # One row per day of a three-day search, as D4H records a shift.
    rows = [
      row(~U[2025-07-10 15:00:00Z], ~U[2025-07-11 03:00:00Z], @primary),
      row(~U[2025-07-11 15:00:00Z], ~U[2025-07-12 03:00:00Z], @primary),
      row(~U[2025-07-12 15:00:00Z], ~U[2025-07-12 21:00:00Z], @primary)
    ]

    assert minutes(rows) == {30 * 60, 0}
  end

  test "counts the row's own times, not D4H's duration" do
    # D4H's duration says 4 hours; the row's times say 2.
    rows = [
      row(~U[2025-03-01 17:00:00Z], ~U[2025-03-01 19:00:00Z], @primary, %{
        duration_in_minutes: 240
      })
    ]

    assert minutes(rows) == {120, 0}
  end

  test "falls back to D4H's duration when the finish is missing" do
    rows = [
      row(~U[2025-03-01 17:00:00Z], nil, @primary, %{duration_in_minutes: 45}),
      row(~U[2025-03-02 17:00:00Z], nil, @secondary, %{duration_in_minutes: nil})
    ]

    assert minutes(rows) == {45, 0}
  end

  test "a zero-length row counts nothing" do
    rows = [row(~U[2025-03-01 17:00:00Z], ~U[2025-03-01 17:00:00Z], @primary)]
    assert minutes(rows) == {0, 0}
  end

  test "a row that finishes before it starts counts nothing" do
    rows = [
      row(~U[2025-03-01 17:00:00Z], ~U[2025-03-01 15:00:00Z], @primary, %{
        duration_in_minutes: 120
      })
    ]

    assert minutes(rows) == {0, 0}
  end

  test "a row over 24 hours counts in full" do
    rows = [row(~U[2025-08-01 15:00:00Z], ~U[2025-08-03 15:00:00Z], @primary)]
    assert minutes(rows) == {48 * 60, 0}
  end

  test "overlapping rows of one kind count each minute once" do
    rows = [
      row(~U[2025-03-01 17:00:00Z], ~U[2025-03-01 20:00:00Z], @primary),
      row(~U[2025-03-01 19:00:00Z], ~U[2025-03-01 21:00:00Z], @primary),
      # Entirely inside the first.
      row(~U[2025-03-01 17:30:00Z], ~U[2025-03-01 18:00:00Z], @primary)
    ]

    assert minutes(rows) == {4 * 60, 0}
  end

  test "rows that only touch both count in full" do
    rows = [
      row(~U[2025-03-01 17:00:00Z], ~U[2025-03-01 19:00:00Z], @secondary),
      row(~U[2025-03-01 19:00:00Z], ~U[2025-03-01 21:00:00Z], @secondary)
    ]

    assert minutes(rows) == {0, 4 * 60}
  end

  test "where primary and secondary overlap, the overlap is primary" do
    rows = [
      row(~U[2025-03-01 17:00:00Z], ~U[2025-03-01 20:00:00Z], @primary),
      # An hour before, an hour during, and an hour after the primary row.
      row(~U[2025-03-01 16:00:00Z], ~U[2025-03-01 21:00:00Z], @secondary)
    ]

    assert minutes(rows) == {180, 120}
  end

  test "a secondary row inside a primary row adds nothing" do
    rows = [
      row(~U[2025-03-01 17:00:00Z], ~U[2025-03-01 20:00:00Z], @primary),
      row(~U[2025-03-01 18:00:00Z], ~U[2025-03-01 19:00:00Z], @secondary)
    ]

    assert minutes(rows) == {180, 0}
  end

  test "rows of different members never merge" do
    rows = [
      row(~U[2025-03-01 17:00:00Z], ~U[2025-03-01 20:00:00Z], @primary),
      row(~U[2025-03-01 17:00:00Z], ~U[2025-03-01 20:00:00Z], @primary, %{member_id: 2})
    ]

    assert hours(rows, 2025, 1).primary_minutes == 180
    assert hours(rows, 2025, 2).primary_minutes == 180
  end

  test "an activity with neither tag counts nothing" do
    rows = [
      row(~U[2025-03-01 17:00:00Z], ~U[2025-03-01 20:00:00Z], ["Social"]),
      row(~U[2025-03-02 17:00:00Z], ~U[2025-03-02 20:00:00Z], []),
      row(~U[2025-03-03 17:00:00Z], ~U[2025-03-03 20:00:00Z], nil)
    ]

    assert minutes(rows) == {0, 0}
  end

  test "an activity with both tags counts as primary, once" do
    rows = [row(~U[2025-03-01 17:00:00Z], ~U[2025-03-01 20:00:00Z], @primary ++ @secondary)]
    assert minutes(rows) == {180, 0}
  end

  test "counts the organization's hours tags, not the default ones" do
    org_tags = %{primary: "SRVTC Primary Activity", secondary: "SRVTC Secondary Activity"}

    rows = [
      row(~U[2025-03-01 17:00:00Z], ~U[2025-03-01 18:00:00Z], ["SRVTC Primary Activity"]),
      row(~U[2025-03-02 17:00:00Z], ~U[2025-03-02 19:00:00Z], ["SRVTC Secondary Activity"]),
      row(~U[2025-03-03 17:00:00Z], ~U[2025-03-03 20:00:00Z], @primary)
    ]

    hours =
      rows |> CountTaxCreditHours.count(2025, @timezone, org_tags) |> CountTaxCreditHours.get(1)

    assert {hours.primary_minutes, hours.secondary_minutes} == {60, 120}
  end

  test "8 pm on December 31 in the team's time zone counts toward that year" do
    # 20:00 December 31, 2025 in Vancouver.
    rows = [row(~U[2026-01-01 04:00:00Z], ~U[2026-01-01 05:00:00Z], @primary)]

    assert minutes(rows, 2025) == {60, 0}
    assert minutes(rows, 2026) == {0, 0}
  end

  test "midnight on January 1 in the team's time zone starts the year" do
    rows = [row(~U[2026-01-01 08:00:00Z], ~U[2026-01-01 09:00:00Z], @primary)]

    assert minutes(rows, 2025) == {0, 0}
    assert minutes(rows, 2026) == {60, 0}
  end

  test "a shift across New Year counts toward the year it started" do
    # 22:00 December 31, 2025 to 02:00 January 1, 2026 in Vancouver.
    rows = [row(~U[2026-01-01 06:00:00Z], ~U[2026-01-01 10:00:00Z], @primary)]

    assert minutes(rows, 2025) == {240, 0}
    assert minutes(rows, 2026) == {0, 0}
  end

  describe "chores (#584)" do
    test "chores in two categories in one month both count in full" do
      # Both start at 00:00 on October 1, so on a timeline the shorter would vanish.
      assert minutes([chore(45), chore(10)], 2026) == {55 * 60, 0}
    end

    test "a hand-made tracker that runs into a month's chores counts beside them" do
      # 00:00 September 30 to 12:00 October 1 in Vancouver: 36 hours, 12 of them on
      # October 1, where the chores start.
      tracker = row(~U[2026-09-30 07:00:00Z], ~U[2026-10-01 19:00:00Z], @primary)

      assert minutes([tracker, chore(45)], 2026) == {81 * 60, 0}
    end

    test "a chore counts beside an activity at the same time" do
      training = row(~U[2026-10-01 07:00:00Z], ~U[2026-10-01 10:00:00Z], @primary)

      assert minutes([training, chore(4)], 2026) == {7 * 60, 0}
    end

    test "a secondary chore keeps its hours beside a primary activity" do
      training = row(~U[2026-10-01 07:00:00Z], ~U[2026-10-01 10:00:00Z], @primary)

      assert minutes([training, chore(4, @secondary)], 2026) == {3 * 60, 4 * 60}
    end

    test "a chore with no times counts D4H's duration" do
      untimed =
        row(~U[2026-10-01 07:00:00Z], nil, @primary, %{logged: true, duration_in_minutes: 90})

      assert minutes([untimed, chore(2)], 2026) == {90 + 2 * 60, 0}
    end

    test "rows on a team's own zero-length activity still merge" do
      # Not a chore event, so its made-up time can't be told from a real one.
      start = ~U[2026-10-01 07:00:00Z]
      tracker = row(start, DateTime.add(start, 10 * 3600), @primary)
      training = row(start, DateTime.add(start, 4 * 3600), @primary)

      assert minutes([tracker, training], 2026) == {10 * 60, 0}
    end

    test "activities that overlap still count once beside chores" do
      training = row(~U[2026-10-03 01:00:00Z], ~U[2026-10-03 04:00:00Z], @primary)
      callout = row(~U[2026-10-03 03:00:00Z], ~U[2026-10-03 06:00:00Z], @primary)

      assert minutes([training, callout, chore(2)], 2026) == {5 * 60 + 2 * 60, 0}
    end
  end

  describe "random cases" do
    # Starts fall within 36 hours of the moments that have gone wrong or could: each
    # year's first minute in Vancouver and in UTC, 8 hours apart (#29), and both clock
    # changes of 2025.
    @anchors [
      ~U[2025-01-01 08:00:00Z],
      ~U[2026-01-01 08:00:00Z],
      ~U[2025-03-09 10:00:00Z],
      ~U[2025-11-02 09:00:00Z],
      ~U[2025-07-01 07:00:00Z]
    ]

    # As BuildChoreEvent starts every chore row: 00:00 on the 1st, in Vancouver.
    @month_starts [~U[2025-02-01 08:00:00Z], ~U[2025-10-01 07:00:00Z], ~U[2025-11-01 07:00:00Z]]

    @years [2024, 2025, 2026]
    @member_ids [1, 2]

    property "rows with no logged time count each minute once, primary first, in the year they started" do
      check all rows <- list_of(plain_row(), max_length: 12) do
        assert_counts(rows)
      end
    end

    property "rows with logged time add up beside the others and never merge (#584)" do
      check all plain <- list_of(plain_row(), max_length: 6),
                logged <- list_of(logged_row(), min_length: 1, max_length: 6) do
        assert_counts(plain ++ logged)
      end
    end

    property "a row with no finish counts D4H's duration" do
      check all plain <- list_of(plain_row(), max_length: 6),
                unfinished <- list_of(unfinished_row(), min_length: 1, max_length: 6) do
        assert_counts(plain ++ unfinished)
      end
    end

    defp plain_row do
      gen all member_id <- member_of(@member_ids),
              anchor <- member_of(@anchors),
              offset <- integer(-2160..2160),
              length <- length_in_minutes(),
              tags <- tags() do
        started_at = DateTime.add(anchor, offset, :minute)
        row(started_at, DateTime.add(started_at, length, :minute), tags, %{member_id: member_id})
      end
    end

    defp logged_row do
      gen all member_id <- member_of(@member_ids),
              started_at <- member_of(@month_starts ++ @anchors),
              length <- length_in_minutes(),
              tags <- tags() do
        row(started_at, DateTime.add(started_at, length, :minute), tags, %{
          member_id: member_id,
          logged: true
        })
      end
    end

    defp unfinished_row do
      gen all member_id <- member_of(@member_ids),
              started_at <- member_of(@month_starts ++ @anchors),
              duration <- one_of([constant(nil), integer(0..3000)]),
              logged <- boolean(),
              tags <- tags() do
        row(started_at, nil, tags, %{
          member_id: member_id,
          logged: logged,
          duration_in_minutes: duration
        })
      end
    end

    defp length_in_minutes,
      do: frequency([{1, constant(0)}, {6, integer(1..600)}, {1, integer(601..3000)}])

    defp tags, do: member_of([@primary, @secondary, @primary ++ @secondary, ["Social"], nil])

    defp assert_counts(rows) do
      for year <- @years, member_id <- @member_ids do
        {primary, secondary} = minute_grid(rows, year, member_id)

        assert hours(rows, year, member_id) == %{
                 primary_minutes: primary,
                 secondary_minutes: secondary,
                 total_minutes: primary + secondary
               }
      end
    end

    defp minute_grid(rows, year, member_id) do
      rows =
        for row <- rows,
            row.member_id == member_id,
            DateTime.shift_zone!(row.started_at, @timezone).year == year,
            do: row

      {added, plain} = Enum.split_with(rows, &(&1.logged or is_nil(&1.finished_at)))
      primary = marked(plain, "Primary Hours")
      secondary = plain |> marked("Secondary Hours") |> MapSet.difference(primary)

      {MapSet.size(primary) + own_minutes(added, :primary),
       MapSet.size(secondary) + own_minutes(added, :secondary)}
    end

    defp marked(rows, tag) do
      for row <- rows,
          tag in (row.tags || []),
          minute <- minute_of(row.started_at)..(minute_of(row.finished_at) - 1)//1,
          into: MapSet.new(),
          do: minute
    end

    defp minute_of(datetime), do: div(DateTime.to_unix(datetime), 60)

    defp own_minutes(rows, kind) do
      for row <- rows, kind_of(row.tags || []) == kind, reduce: 0 do
        sum -> sum + own_minutes(row)
      end
    end

    defp own_minutes(%{finished_at: nil} = row), do: row.duration_in_minutes || 0
    defp own_minutes(row), do: minute_of(row.finished_at) - minute_of(row.started_at)

    defp kind_of(tags) do
      cond do
        "Primary Hours" in tags -> :primary
        "Secondary Hours" in tags -> :secondary
        true -> nil
      end
    end
  end
end
