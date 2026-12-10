defmodule App.Operation.AddAwayPeriodTest do
  use ExUnit.Case, async: true

  alias App.Operation.AddAwayPeriod

  @timezone "America/Vancouver"
  # 5 pm on Dec 9 in Vancouver: Dec 10 in UTC.
  @now ~U[2026-12-10 01:00:00Z]

  # A leave date is the start of its day on the team's clock, as the sync keeps it.
  defp period(left_on),
    do:
      left_on
      |> Service.Convert.day_start(@timezone)
      |> AddAwayPeriod.rejoin_period(@now, @timezone)

  describe "rejoin_period/3 (#1189)" do
    test "the time retired, from the day they left to yesterday on the team's clock" do
      assert period(~D[2026-08-11]) ==
               %{starts_on: ~D[2026-08-11], ends_on: ~D[2026-12-08], reason: "Retired"}
    end

    test "only after more than 30 days" do
      assert period(~D[2026-11-09]) == nil
      assert %{starts_on: ~D[2026-11-08], ends_on: ~D[2026-12-08]} = period(~D[2026-11-08])
    end

    test "none for a leave date still to come, or none at all" do
      assert period(~D[2027-01-15]) == nil
      assert AddAwayPeriod.rejoin_period(nil, @now, @timezone) == nil
    end
  end
end
