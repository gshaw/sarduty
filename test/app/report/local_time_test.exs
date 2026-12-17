defmodule App.Report.LocalTimeTest do
  use App.DataCase

  alias App.Report.LocalTime

  @zones ~w(America/Vancouver America/Edmonton America/Regina America/Winnipeg
            America/Toronto America/Halifax America/St_Johns Europe/London Australia/Sydney)

  # Before and after British Columbia's last clock change, November 1, 2026.
  @times for year <- 2020..2028,
             month <- 1..12,
             do: year |> Date.new!(month, 15) |> DateTime.new!(~T[12:00:00])

  test "Postgres and tzdata read the same time on the clock" do
    for zone <- @zones do
      sql =
        IO.iodata_to_binary([
          "SELECT ",
          LocalTime.local("t", zone),
          " FROM unnest($1::timestamp[]) t"
        ])

      utc = Enum.map(@times, &DateTime.to_naive/1)
      %{rows: rows} = Repo.query!(sql, [utc])
      read = for [time] <- rows, do: NaiveDateTime.truncate(time, :second)
      local = for time <- @times, do: time |> DateTime.shift_zone!(zone) |> DateTime.to_naive()
      assert {zone, read} == {zone, local}
    end
  end

  test "a day starts at midnight on the clock" do
    for zone <- @zones, day <- [~D[2026-07-15], ~D[2027-01-15]] do
      sql = IO.iodata_to_binary(["SELECT ", LocalTime.day_start("$1::date", zone)])
      %{rows: [[start]]} = Repo.query!(sql, [day])
      expected = day |> DateTime.new!(~T[00:00:00], zone) |> DateTime.shift_zone!("Etc/UTC")
      assert start |> DateTime.from_naive!("Etc/UTC") |> DateTime.compare(expected) == :eq
    end
  end
end
