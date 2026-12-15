defmodule App.Model.ChecklistTest do
  use ExUnit.Case, async: true

  alias App.Model.Checklist
  alias App.Model.EquipmentItem

  @zone "Etc/UTC"
  # Wednesday, Dec 16, 2026, noon.
  @now ~U[2026-12-16 12:00:00Z]

  defp checklist(how_often, set_at \\ ~U[2026-11-02 00:00:00Z]),
    do: %Checklist{how_often: how_often, how_often_set_at: set_at}

  defp history(attrs),
    do: Map.merge(%{start: ~U[2026-11-02 00:00:00Z], last_check: nil, finishes: []}, attrs)

  defp due(how_often, attrs, now \\ @now),
    do: how_often |> checklist() |> Checklist.due_on(history(attrs), now, @zone)

  describe "due_on/4" do
    test "Every week with the last check Dec 14 is due Dec 21" do
      assert due(:every_week, %{last_check: ~U[2026-12-14 09:00:00Z]}) == ~D[2026-12-21]
      assert due(:every_2_weeks, %{last_check: ~U[2026-12-14 09:00:00Z]}) == ~D[2026-12-28]
      assert due(:every_4_weeks, %{last_check: ~U[2026-12-14 09:00:00Z]}) == ~D[2027-01-11]
    end

    test "Every 2, 3, or 6 months or every year is that many calendar months on" do
      last = %{last_check: ~U[2026-12-14 09:00:00Z]}
      assert due(:every_2_months, last) == ~D[2027-02-14]
      assert due(:every_3_months, last) == ~D[2027-03-14]
      assert due(:every_6_months, last) == ~D[2027-06-14]
      assert due(:every_year, last) == ~D[2027-12-14]
      assert due(:every_year, %{}) == ~D[2026-11-02]
    end

    test "a month on from a month's end is the next one's last day" do
      assert due(:every_2_months, %{last_check: ~U[2026-12-31 09:00:00Z]}) == ~D[2027-02-28]
      assert due(:every_3_months, %{last_check: ~U[2026-11-30 09:00:00Z]}) == ~D[2027-02-28]
      assert due(:every_6_months, %{last_check: ~U[2026-08-31 09:00:00Z]}) == ~D[2027-02-28]
      assert due(:every_year, %{last_check: ~U[2028-02-29 09:00:00Z]}) == ~D[2029-02-28]
    end

    test "the month counts from the last check's day on the team's clock" do
      vancouver =
        :every_3_months
        |> checklist()
        |> Checklist.due_on(
          history(%{last_check: ~U[2027-01-01 05:00:00Z]}),
          @now,
          "America/Vancouver"
        )

      assert vancouver == ~D[2027-03-31]
    end

    test "never checked, it's due from the item's start" do
      assert due(:every_week, %{}) == ~D[2026-11-02]

      set = checklist(:every_week, ~U[2026-11-02 00:00:00Z])
      copied_later = %EquipmentItem{inserted_at: ~U[2026-12-09 15:00:00Z]}
      copied_before = %EquipmentItem{inserted_at: ~U[2026-01-09 15:00:00Z]}
      assert Checklist.start(set, copied_later) == ~U[2026-12-09 15:00:00Z]
      assert Checklist.start(set, copied_before) == ~U[2026-11-02 00:00:00Z]
    end

    test "After each activity: the first activity to finish after the last check" do
      last = ~U[2026-12-10 09:00:00Z]

      assert due(:after_activity, %{last_check: last, finishes: [~U[2026-12-12 22:00:00Z]]}) ==
               ~D[2026-12-12]

      assert due(:after_activity, %{last_check: last, finishes: [~U[2026-12-09 22:00:00Z]]}) ==
               nil

      two = [~U[2026-12-14 22:00:00Z], ~U[2026-12-12 22:00:00Z]]
      assert due(:after_activity, %{last_check: last, finishes: two}) == ~D[2026-12-12]
    end

    test "After each activity: one before How often was set doesn't count" do
      assert due(:after_activity, %{finishes: [~U[2026-10-30 22:00:00Z]]}) == nil
    end

    test "an activity counts only once it has finished" do
      tonight = ~U[2026-12-16 21:00:00Z]
      assert due(:after_activity, %{finishes: [tonight]}) == nil
      assert due(:after_activity, %{finishes: [tonight]}, tonight) == ~D[2026-12-16]
    end

    test "Before each use and Any time are never due" do
      assert due(:before_use, %{}) == nil
      assert due(:any_time, %{}) == nil
    end
  end

  describe "strip/4" do
    defp item(checks, start \\ ~U[2026-11-02 00:00:00Z]),
      do: %{start: start, finishes: [], checks: Enum.map(checks, &check/1)}

    defp check({at, problem?}), do: %{at: at, problem?: problem?}
    defp check(at), do: %{at: at, problem?: false}

    defp states(items, how_often \\ :every_week, set_at \\ ~U[2026-11-02 00:00:00Z]) do
      how_often
      |> checklist(set_at)
      |> Checklist.strip(items, @now, @zone)
      |> Map.new(&{&1.monday, &1.state})
    end

    test "12 weeks, oldest first, the last one this week" do
      strip = :every_week |> checklist() |> Checklist.strip([], @now, @zone)
      assert length(strip) == 12
      assert List.first(strip).monday == ~D[2026-09-28]
      assert List.last(strip).monday == ~D[2026-12-14]
    end

    test "a Problem and a missed item make a week red; a missed item alone amber" do
      checked = item([~U[2026-11-03 09:00:00Z], {~U[2026-11-17 09:00:00Z], true}])
      missed = item([~U[2026-11-03 09:00:00Z]])
      weeks = states([checked, missed])

      assert weeks[~D[2026-11-02]] == :green
      assert weeks[~D[2026-11-09]] == :amber
      assert weeks[~D[2026-11-16]] == :red
    end

    test "a check alone is green, nothing due grey" do
      weeks = states([item([~U[2026-11-03 09:00:00Z]])], :before_use)
      assert weeks[~D[2026-11-02]] == :green
      assert weeks[~D[2026-11-09]] == :grey
    end

    test "a week before How often was last set is never amber" do
      old_check = item([~U[2026-10-06 09:00:00Z]])
      weeks = states([old_check])
      assert weeks[~D[2026-10-05]] == :green
      assert weeks[~D[2026-10-19]] == :grey
      assert weeks[~D[2026-10-26]] == :grey
      assert weeks[~D[2026-11-02]] == :amber
    end

    test "a week before the item was first copied is never amber" do
      copied = item([], ~U[2026-12-09 15:00:00Z])
      weeks = states([copied])
      assert weeks[~D[2026-11-30]] == :grey
      assert weeks[~D[2026-12-07]] == :amber
    end
  end
end
