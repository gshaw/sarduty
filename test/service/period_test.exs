defmodule Service.PeriodTest do
  use ExUnit.Case, async: true

  alias Service.Period

  @tz "America/Vancouver"

  test "letter season is January to April in the team's zone" do
    assert Period.letter_season?(~U[2026-04-30 20:00:00Z], @tz)
    refute Period.letter_season?(~U[2026-05-01 08:00:00Z], @tz)
    # Still December 31 in Vancouver.
    refute Period.letter_season?(~U[2026-01-01 07:00:00Z], @tz)
  end

  test "the open years are this year, and last year too in letter season" do
    assert Period.open_years(~U[2026-03-15 18:00:00Z], @tz) == [2025, 2026]
    assert Period.open_years(~U[2026-10-17 18:00:00Z], @tz) == [2026]
  end

  test "the open years start on January 1 of the oldest, in the team's zone" do
    assert Period.open_years_start(~U[2026-03-15 18:00:00Z], @tz) == ~U[2025-01-01 08:00:00Z]
    assert Period.open_years_start(~U[2026-10-17 18:00:00Z], @tz) == ~U[2026-01-01 08:00:00Z]
  end

  describe "a filter's period" do
    @filter_now ~U[2026-10-18 20:30:15.123456Z]

    test "a rolling period is today and that many days before it, whole days (#784)" do
      assert Service.Period.bounds("90d", "America/Vancouver", @filter_now) ==
               {~U[2026-07-20 07:00:00Z], ~U[2026-10-19 07:00:00Z]}
    end

    test "a year is the calendar year in the team's time zone" do
      assert Service.Period.bounds("2026", "America/Vancouver", @filter_now) ==
               {~U[2026-01-01 08:00:00Z], ~U[2027-01-01 07:00:00Z]}

      assert Service.Period.bounds(2026, "America/Vancouver", @filter_now) ==
               {~U[2026-01-01 08:00:00Z], ~U[2027-01-01 07:00:00Z]}
    end
  end

  describe "the last n months (#1116)" do
    test "are whole calendar months, this one included, in the team's zone" do
      november = ~U[2026-11-25 20:00:00Z]
      assert Period.month_dates(3, november, @tz) == {~D[2026-09-01], ~D[2026-11-30]}
      assert Period.month_dates(1, november, @tz) == {~D[2026-11-01], ~D[2026-11-30]}

      assert Period.month_dates(12, ~U[2027-01-15 20:00:00Z], @tz) ==
               {~D[2026-02-01], ~D[2027-01-31]}

      # Still October 31 in Vancouver.
      assert Period.month_dates(1, ~U[2026-11-01 05:00:00Z], @tz) ==
               {~D[2026-10-01], ~D[2026-10-31]}
    end

    test "are written mo, never m, and a filter's days period doesn't take them" do
      assert Period.month_kinds() == [
               {"This month", "1mo"},
               {"Last 3 months", "3mo"},
               {"Last 6 months", "6mo"},
               {"Last 12 months", "12mo"}
             ]

      assert Period.month_period?("3mo")
      refute Period.month_period?("3m")
      refute Period.valid?("3mo")
      assert Period.valid?("90d")
    end
  end

  describe "a report's period (#1137)" do
    # December 3, 2026, mid-afternoon in Vancouver.
    @report_now ~U[2026-12-03 22:00:00Z]

    test "reads each form to its first and last day, and its UTC bounds" do
      assert Period.days("12mo", @report_now, @tz) == {~D[2026-01-01], ~D[2026-12-31]}
      assert Period.days("30d", @report_now, @tz) == {~D[2026-11-03], ~D[2026-12-03]}
      assert Period.days("1mo", @report_now, @tz) == {~D[2026-12-01], ~D[2026-12-31]}
      assert Period.days("2025", @report_now, @tz) == {~D[2025-01-01], ~D[2025-12-31]}

      assert Period.days("2025-12-01..2026-11-30", @report_now, @tz) ==
               {~D[2025-12-01], ~D[2026-11-30]}

      assert Period.bounds("2025-12-01..2026-11-30", @tz, @report_now) ==
               {~U[2025-12-01 08:00:00Z], ~U[2026-12-01 07:00:00Z]}

      assert Period.bounds("12mo", @tz, @report_now) ==
               {~U[2026-01-01 08:00:00Z], ~U[2027-01-01 07:00:00Z]}

      assert Period.bounds("30d", @tz, @report_now) == Service.DayRange.last(@report_now, @tz, 30)
    end

    test "takes in both days, one day twice, and never All or a last day before the first" do
      assert Period.report?("2026-12-01..2026-12-01")

      assert Period.days("2026-12-01..2026-12-01", @report_now, @tz) ==
               {~D[2026-12-01], ~D[2026-12-01]}

      for value <- ["2026-11-30..2025-12-01", "2026-13-01..2026-12-01", "soon", "all", "45d", nil] do
        refute Period.report?(value), inspect(value)
      end

      assert Period.days("all", @report_now, @tz) == nil
    end

    test "its menu: Pick dates, the last 30 and 90 days and 12 months, then every year" do
      assert Period.report_menu("12mo", [2022, 2019], [], @report_now, @tz) == [
               {"Pick dates…", "2026-01-01..2026-12-31"},
               {"Last 30 days", "30d"},
               {"Last 90 days", "90d"},
               {"Last 12 months", "12mo"},
               {"2026", "2026"},
               {"2025", "2025"},
               {"2024", "2024"},
               {"2023", "2023"},
               {"2022", "2022"},
               {"2021", "2021"},
               {"2020", "2020"},
               {"2019", "2019"}
             ]
    end

    test "on dates, Pick dates holds them; an extra joins its kind; a later year leads" do
      menu =
        Period.report_menu(
          "2025-12-01..2026-11-30",
          [2027],
          ["6mo", "60d", "1mo"],
          @report_now,
          @tz
        )

      assert menu == [
               {"Pick dates", "2025-12-01..2026-11-30"},
               {"Last 30 days", "30d"},
               {"Last 60 days", "60d"},
               {"Last 90 days", "90d"},
               {"This month", "1mo"},
               {"Last 6 months", "6mo"},
               {"Last 12 months", "12mo"},
               {"2027", "2027"},
               {"2026", "2026"}
             ]

      assert Period.report_menu("2015", [], ["2015"], @report_now, @tz) |> Enum.map(&elem(&1, 1)) ==
               ["2015-01-01..2015-12-31", "30d", "90d", "12mo", "2026", "2015"]
    end
  end
end
