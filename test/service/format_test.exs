defmodule Service.FormatTest do
  use ExUnit.Case, async: true

  alias Service.Format

  # 9 a.m. on September 14 in Vancouver.
  @now ~U[2026-09-14 16:00:00Z]
  @zone "America/Vancouver"

  test "chart labels: numbers with separators, whole hours, and plain dates" do
    assert Format.number(7) == "7"
    assert Format.number(1204) == "1,204"
    assert Format.number(-1_234_567) == "-1,234,567"
    assert Format.number(12.6) == "13"
    assert Format.hours(72_299) == "1,204"
    assert Format.date_short(~D[2025-09-28]) == "Sep 28, 2025"
    assert Format.date_span(~D[2025-12-01], ~D[2026-11-30]) == "Dec 1, 2025 to Nov 30, 2026"
    assert Format.date_span(~D[2025-12-01], ~D[2025-12-01]) == "Dec 1, 2025"
    assert Format.date_long(~D[2025-09-28]) == "September 28, 2025"
    assert Format.month_short(~D[2025-09-01]) == "Sep"
    assert Format.month_year_long(~D[2025-09-01]) == "September 2025"
    assert Format.month_in_year(~D[2026-11-01], ~D[2026-12-01]) == "November"
    assert Format.month_in_year(~D[2027-01-01], ~D[2026-12-01]) == "January 2027"
    assert Format.weekday_short(~D[2026-12-15]) == "Tue"
  end

  test "a time follows its date after a comma, with or without the year" do
    assert Format.datetime_short(@now, @zone) == "Sep 14, 2026, 09:00"
    assert Format.datetime_medium(@now, @zone) == "Mon Sep 14, 2026, 09:00"
    assert Format.month_day_time(@now, @zone) == "Sep 14, 09:00"

    assert Format.datetime_range(@now, DateTime.add(@now, 150, :minute), @zone) ==
             "Sep 14, 2026, 09:00–11:30"

    assert Format.datetime_range(@now, DateTime.add(@now, 32, :hour), @zone) ==
             "Sep 14, 2026, 09:00 to Sep 15, 2026, 17:00"

    assert Format.month_day_time_seconds(@now, @zone) == "Sep 14, 09:00:00"
  end

  test "a day with its weekday, alone and as a first and last day (#1267)" do
    assert Format.date_medium(~D[2027-01-11]) == "Mon Jan 11, 2027"

    assert Format.date_medium_span(~D[2027-01-04], ~D[2027-01-11]) ==
             "Mon Jan 4, 2027 to Mon Jan 11, 2027"

    assert Format.date_medium_span(~D[2027-01-04], ~D[2027-01-04]) == "Mon Jan 4, 2027"
  end

  test "a time coming up has its weekday, and its year from a year away (#1267)" do
    now = ~U[2026-12-22 17:30:00Z]
    at = fn date, time -> Service.Convert.local_to_utc(date, time, @zone) end
    soon = at.(~D[2026-12-30], ~T[08:00:00])

    assert Format.datetime_coming_up(soon, now, @zone) == "Wed Dec 30, 08:00"

    next_year = at.(~D[2027-12-21], ~T[23:59:00])
    assert Format.datetime_coming_up(next_year, now, @zone) == "Tue Dec 21, 23:59"

    year_away = at.(~D[2027-12-22], ~T[00:00:00])
    assert Format.datetime_coming_up(year_away, now, @zone) == "Wed Dec 22, 2027, 00:00"

    range = &Format.datetime_range_coming_up(&1, &2, now, @zone)
    day = ~D[2027-01-02]
    morning = at.(day, ~T[08:00:00])
    assert range.(morning, at.(day, ~T[18:00:00])) == "Sat Jan 2, 08:00–18:00"

    eve = at.(~D[2026-12-24], ~T[17:00:00])
    boxing_day = at.(~D[2026-12-26], ~T[18:00:00])
    assert range.(eve, boxing_day) == "Thu Dec 24, 17:00 to Sat Dec 26, 18:00"

    assert range.(next_year, year_away) == "Tue Dec 21, 23:59 to Wed Dec 22, 2027, 00:00"
  end

  test "an off call time every week, by its days (#1267)" do
    {start, finish, last_on} = {~T[07:00:00], ~T[16:00:00], ~D[2027-03-26]}
    weekly = &Format.weekly(&1, start, finish, last_on)

    assert weekly.([1, 2, 3, 4, 5]) == "Weekdays, 07:00–16:00, until Mar 26, 2027"
    assert weekly.([1, 2, 3, 4, 5, 6, 7]) == "Every day, 07:00–16:00, until Mar 26, 2027"
    assert weekly.([5]) == "Every Friday, 07:00–16:00, until Mar 26, 2027"
    assert weekly.([6, 7]) == "Every Sat and Sun, 07:00–16:00, until Mar 26, 2027"
    assert weekly.([1, 3, 5]) == "Every Mon, Wed, and Fri, 07:00–16:00, until Mar 26, 2027"

    assert Enum.map(1..7, &Format.weekday_short/1) == ~w(Mon Tue Wed Thu Fri Sat Sun)
  end

  test "quantities: days, counts, km, tenths, places, and how long a job took" do
    assert Format.days(1) == "1 day"
    assert Format.days(0) == "0 days"
    assert Format.days(30) == "30 days"
    assert Format.days(1095) == "1,095 days"
    assert Format.count(1204, one: "1 member", many: "%d members") == "1,204 members"
    assert Format.months(1) == "1 month"
    assert Format.months(18) == "18 months"
    assert Format.months(12) == "1 year"
    assert Format.months(36) == "3 years"
    assert Format.characters(1) == "1 character"
    assert Format.characters(20) == "20 characters"
    assert Format.file_size(820) == "820 bytes"
    assert Format.file_size(64_200) == "64 KB"
    assert Format.file_size(2_400_000) == "2.4 MB"
    assert Format.file_size(10_000_000) == "10 MB"
    assert Format.percent(62) == "62%"
    assert Format.km(42) == "42 km"
    assert Format.km(1204.4) == "1,204 km"
    assert Format.money(0.67) == "$0.67"
    assert Format.money(1204.5) == "$1,204.50"
    assert Format.money(12) == "$12.00"
    assert Format.money(-3.5) == "-$3.50"
    # Exact: half a cent rounds up, from a decimal or a float as written.
    assert "11.265" |> Decimal.new() |> Format.money() == "$11.27"
    assert Format.money(1.005) == "$1.01"
    assert "75.1" |> Decimal.new() |> Format.money() == "$75.10"
    assert Format.tenths(1.5) == "1.5"
    assert Format.tenths(2) == "2.0"
    assert Format.coordinate({49.75533, -123.1311}, 5) == "49.75533, -123.13110"
    assert Format.coordinate({49.75533, -123.1311}, 3) == "49.755, -123.131"
    assert Format.coordinate("unknown", 3) == "unknown"
    assert Format.run_time(850) == "850 ms"
    assert Format.run_time(4_200) == "4.2 s"
    assert Format.run_time(210_000) == "3.5 min"
  end

  test "duration: hours and minutes, whole hours spelled out, minutes alone under an hour" do
    assert Format.duration(212 * 60 + 30) == "212h 30m"
    assert Format.duration(18 * 60 + 5) == "18h 5m"
    assert Format.duration(202 * 60) == "202 hours"
    assert Format.duration(60) == "1 hour"
    assert Format.duration(45) == "45 min"
    assert Format.duration(0) == "0 hours"
    assert Format.duration(1204 * 60 + 30) == "1,204h 30m"
    assert Format.duration(89.6) == "1h 30m"
  end

  describe "minutes_ago/3" do
    test "counts minutes, then hours, then gives the time" do
      assert @now |> DateTime.add(-30, :second) |> Format.minutes_ago(@now, @zone) == "just now"
      assert @now |> DateTime.add(-4, :minute) |> Format.minutes_ago(@now, @zone) == "4 min ago"
      assert @now |> DateTime.add(-61, :minute) |> Format.minutes_ago(@now, @zone) == "1 hour ago"
      assert @now |> DateTime.add(-5, :hour) |> Format.minutes_ago(@now, @zone) == "5 hours ago"
      assert @now |> DateTime.add(-2, :day) |> Format.minutes_ago(@now, @zone) =~ "2026"
      assert Format.minutes_ago(nil, @now, @zone) == nil
    end
  end

  describe "time_ago/3" do
    test "counts minutes and hours for a day, then calendar days" do
      assert @now |> DateTime.add(-4, :minute) |> Format.time_ago(@now, @zone) == "4 min ago"
      assert @now |> DateTime.add(-23, :hour) |> Format.time_ago(@now, @zone) == "23 hours ago"
      assert @now |> DateTime.add(-25, :hour) |> Format.time_ago(@now, @zone) == "Yesterday"
      assert @now |> DateTime.add(-4, :day) |> Format.time_ago(@now, @zone) == "4 days ago"
      assert Format.time_ago(nil, @now, @zone) == nil
    end
  end

  describe "day_coming_up/3 and starts_in/2" do
    test "names today and tomorrow in the team's zone, then the date" do
      # 11 p.m. on the 14th in Vancouver, though already the 15th in UTC.
      assert Format.day_coming_up(~U[2026-09-15 06:00:00Z], @now, @zone) == "Today"
      assert Format.day_coming_up(~U[2026-09-15 16:00:00Z], @now, @zone) == "Tomorrow"
      assert Format.day_coming_up(~U[2026-09-19 16:00:00Z], @now, @zone) == "Sat Sep 19"
    end

    test "counts minutes, then hours, before and after the start" do
      assert @now |> DateTime.add(25, :minute) |> Format.starts_in(@now) == "in 25 min"
      assert @now |> DateTime.add(61, :minute) |> Format.starts_in(@now) == "in 1 hour"
      assert @now |> DateTime.add(-40, :minute) |> Format.starts_in(@now) == "started 40 min ago"
      assert @now |> DateTime.add(-3, :hour) |> Format.starts_in(@now) == "started 3 hours ago"
    end
  end

  describe "days_ago/3" do
    test "counts calendar days in the team's zone, not UTC" do
      # 11 p.m. on the 13th in Vancouver, though already the 14th in UTC.
      assert Format.days_ago(~U[2026-09-14 06:00:00Z], @now, @zone) == "Yesterday"
      assert Format.days_ago(~U[2026-09-14 08:00:00Z], @now, @zone) == "Today"
    end

    test "counts days for the first six weeks, then months, then years after 18 months" do
      assert Format.days_ago(~U[2026-09-02 16:00:00Z], @now, @zone) == "12 days ago"
      assert Format.days_ago(~U[2026-07-31 16:00:00Z], @now, @zone) == "1 month ago"
      assert Format.days_ago(~U[2026-05-14 16:00:00Z], @now, @zone) == "4 months ago"
      assert Format.days_ago(~U[2021-09-14 16:00:00Z], @now, @zone) == "5 years ago"
    end

    test "is blank for a user never seen" do
      assert Format.days_ago(nil, @now, @zone) == nil
    end
  end

  test "and_list joins names, the last after and" do
    assert Format.and_list(["Dana Clark"]) == "Dana Clark"
    assert Format.and_list(["Dana Clark", "Eli Haddad"]) == "Dana Clark and Eli Haddad"
    assert Format.and_list(["A", "B", "C"]) == "A, B, and C"
  end

  test "or_list joins names, the last after or" do
    assert Format.or_list(["Dana Clark"]) == "Dana Clark"
    assert Format.or_list(["Dana Clark", "Eli Haddad"]) == "Dana Clark or Eli Haddad"
    assert Format.or_list(["A", "B", "C"]) == "A, B, or C"
  end
end
