defmodule Service.Period do
  @moduledoc """
  The spans of time SAR Duty means by its words for when, defined once so every page and
  job agrees. All take `now` and the team's time zone.

  - **Upcoming** and **Past**: an activity not finished before today, and one that was.
    Every activity is in one; today's stays Upcoming until midnight (#835). They are
    the activity list's `finished_at >= TODAY` and `finished_at < TODAY`.
  - **Up to 2 weeks ahead**: every activity that starts by the end of the 14th day after
    today, with no limit going back. The activity list opens on it, as
    `started_at <= NEXT_N_DAYS:14`.
  - **Recent**: the last 30 days. The activity list's "Last 30 days" and the drafts count.
  - **The last n days**: today and the n days before it, whole days in the team's time
    zone (`Service.DayRange.last/3`). Recent, a filter's rolling period, the attendance
    check, and a report's `LAST_N_DAYS` all mean this (#784).
  - **Letter season**: January to April. Members file their taxes by April 30.
  - **Open years**: this year, and last year too in letter season. Letters can still be
    made or changed for these years, so their activities must match D4H.
  - **A filter's period**: All, a year as `"2026"`, or the last 30 to 365 days as
    `"90d"`. The members list and a member's activities offer the same.
  - **The last n months**: whole calendar months, this one included, as `"3mo"` (#1116).
    In November 2026, `"3mo"` is September 1 to November 30. A month is `mo`, never `m`,
    which is minutes in a duration. Only Chores offers them, so a month's chore activity
    shows whole or not at all; `valid?/1` doesn't take them.
  - **Dates**: two days, both included, as `"2025-12-01..2026-11-30"` (#1137). A
    report's period (`report?/1`) takes these, the last n days and months, and a year,
    never All.
  """

  @recent_days 30
  @letter_months 1..4
  @rolling_days [30, 60, 90, 180, 365]
  @rolling_months [1, 3, 6, 12]

  @doc "Today's date in `timezone`."
  def today(%DateTime{} = now, timezone), do: Service.Convert.local_date(now, timezone)

  @doc "Days back that Recent reaches."
  def recent_days, do: @recent_days

  @doc "Whether `now` falls in letter season."
  def letter_season?(%DateTime{} = now, timezone),
    do: DateTime.shift_zone!(now, timezone).month in @letter_months

  @doc "The open years, oldest first."
  def open_years(%DateTime{} = now, timezone) do
    year = Service.YearRange.year_in(now, timezone)
    if letter_season?(now, timezone), do: [year - 1, year], else: [year]
  end

  @doc "When the oldest open year starts, as a UTC `DateTime`."
  def open_years_start(%DateTime{} = now, timezone) do
    {start, _finish} = now |> open_years(timezone) |> hd() |> Service.YearRange.bounds(timezone)
    start
  end

  @doc ~s(The rolling periods a filter offers, as `{label, value}`: "Last 90 days" is `"90d"`.)
  def rolling_kinds, do: Enum.map(@rolling_days, &{"Last #{Service.Format.days(&1)}", "#{&1}d"})

  @doc ~s(The month periods, as `{label, value}`: "Last 3 months" is `"3mo"`, and `"1mo"` is This month.)
  def month_kinds,
    do: Enum.map(@rolling_months, &{Service.Format.last_months(&1), "#{&1}mo"})

  @doc "Whether `value` is a month period, such as `\"3mo\"`."
  def month_period?(value), do: value in Enum.map(@rolling_months, &"#{&1}mo")

  @doc """
  The first and last dates of the last `months` whole months in `timezone`, this one
  included.
  """
  def month_dates(months, %DateTime{} = now, timezone) when months > 0 do
    this_month = now |> today(timezone) |> Date.beginning_of_month()
    {Date.shift(this_month, month: 1 - months), Date.end_of_month(this_month)}
  end

  @doc ~s(Whether `value` is a period a filter takes: `"all"`, a year, or a rolling period.)
  def valid?(value) when is_binary(value),
    do: value == "all" or value =~ ~r/\A\d{4}\z/ or value in Enum.map(@rolling_days, &"#{&1}d")

  def valid?(_value), do: false

  @doc """
  Whether `value` is a period a report takes (#1137): the last n days or months, a year,
  or dates. Never `"all"`.
  """
  def report?(value), do: kind(value) != nil

  @doc """
  What kind of period `value` is: `:days`, `:months`, `:year`, `:dates`, or nil for one
  a report doesn't take.
  """
  def kind(value) when is_binary(value) do
    cond do
      value in Enum.map(@rolling_days, &"#{&1}d") -> :days
      month_period?(value) -> :months
      value =~ ~r/\A\d{4}\z/ -> :year
      parse_dates(value) != nil -> :dates
      true -> nil
    end
  end

  def kind(_value), do: nil

  @doc ~s(Two days as a period: `"2025-12-01..2026-11-30"`.)
  def dates(%Date{} = first, %Date{} = last), do: "#{first}..#{last}"

  @doc ~s(The first and last day of dates, such as `"2025-12-01..2026-11-30"`, or nil.)
  def parse_dates(value) when is_binary(value) do
    with [from, to] <- String.split(value, ".."),
         {:ok, first} <- Date.from_iso8601(from),
         {:ok, last} <- Date.from_iso8601(to),
         true <- Date.compare(first, last) != :gt do
      {first, last}
    else
      _other -> nil
    end
  end

  def parse_dates(_value), do: nil

  @doc """
  The first and last day of a report's period in `timezone`, on `now`'s day: the last n
  days, the last n whole months, a year, or the dates. Nil for All or anything else.
  """
  def days(period, %DateTime{} = now, timezone) do
    case kind(period) do
      :days ->
        {n, "d"} = Integer.parse(period)
        today = today(now, timezone)
        {Date.add(today, -n), today}

      :months ->
        {n, "mo"} = Integer.parse(period)
        month_dates(n, now, timezone)

      :year ->
        year = String.to_integer(period)
        {Date.new!(year, 1, 1), Date.new!(year, 12, 31)}

      :dates ->
        parse_dates(period)

      nil ->
        nil
    end
  end

  @doc ~s(A report's period as a menu shows it: "Last 60 days", "This month", "2026", or "Pick dates".)
  def label(period) do
    case kind(period) do
      :days -> period |> Integer.parse() |> elem(0) |> then(&"Last #{Service.Format.days(&1)}")
      :months -> period |> Integer.parse() |> elem(0) |> Service.Format.last_months()
      :year -> period
      :dates -> "Pick dates"
    end
  end

  @report_kinds ["30d", "90d", "12mo"]

  @doc """
  A report's period menu (#1137): Pick dates first, its value the dates `picked` covers,
  so picking it keeps them; then the last 30 and 90 days and 12 months; then each year
  from this year, or the newest of `years` when later, back to the oldest. `extras`, such
  as the pick and the filter's default, join their kind when the menu lacks them. Dates
  add none.
  """
  def report_menu(picked, years, extras, %DateTime{} = now, timezone) do
    {first, last} = days(picked, now, timezone)
    pick_dates = if kind(picked) == :dates, do: "Pick dates", else: "Pick dates…"
    this_year = today(now, timezone).year

    presets = extras |> presets() |> Enum.map(&{label(&1), &1})
    years = this_year |> menu_years(years, extras) |> Enum.map(&{"#{&1}", "#{&1}"})
    [{pick_dates, dates(first, last)} | presets] ++ years
  end

  defp presets(extras) do
    (@report_kinds ++ Enum.filter(extras, &(kind(&1) in [:days, :months])))
    |> Enum.uniq()
    |> Enum.sort_by(&preset_order/1)
  end

  defp preset_order(period) do
    {n, unit} = Integer.parse(period)
    {if(unit == "d", do: 0, else: 1), n}
  end

  defp menu_years(this_year, years, extras) do
    {oldest, newest} = Enum.min_max([this_year | years])
    extra_years = for e <- extras, kind(e) == :year, do: String.to_integer(e)

    newest..oldest//-1
    |> Enum.concat(extra_years)
    |> Enum.uniq()
    |> Enum.sort(:desc)
  end

  @doc """
  The UTC `{start, finish}` a period covers, as `Service.YearRange` bounds: start
  inclusive, finish exclusive. The last n days, a year, and, for a report, the last n
  months and dates (`days/3`).
  """
  def bounds(year, timezone, _now) when is_integer(year),
    do: Service.YearRange.bounds(year, timezone)

  def bounds(period, timezone, %DateTime{} = now) when is_binary(period) do
    case kind(period) do
      :days ->
        {days, "d"} = Integer.parse(period)
        Service.DayRange.last(now, timezone, days)

      :year ->
        Service.YearRange.bounds(period, timezone)

      _months_or_dates ->
        {first, last} = days(period, now, timezone)
        after_last = Date.add(last, 1)

        {Service.DayRange.start_of_day(first, timezone),
         Service.DayRange.start_of_day(after_last, timezone)}
    end
  end
end
