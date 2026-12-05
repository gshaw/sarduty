defmodule App.Model.SafetyReportTest do
  use ExUnit.Case, async: true

  alias App.Model.SafetyReport

  @choices %{
    activity_ids: [],
    category_ids: [1],
    severity_ids: [2],
    timezone: "America/Vancouver"
  }

  defp params(extra) do
    Map.merge(
      %{
        "starts_at_local" => "2026-10-30T16:20",
        "d4h_category_id" => "1",
        "d4h_severity_id" => "2",
        "description" => "A rock came down the slope.",
        "address" => "Ridge trail"
      },
      extra
    )
  end

  # The form shows the minute, so a copy from D4H with seconds kept them through a save.
  test "a change that leaves When alone keeps the time it had" do
    report = %SafetyReport{starts_at: ~U[2026-10-30 23:20:45Z], d4h_category_id: 1}
    changeset = SafetyReport.changeset(report, params(%{"description" => "More."}), @choices)
    assert Ecto.Changeset.get_field(changeset, :starts_at) == ~U[2026-10-30 23:20:45Z]

    changeset =
      SafetyReport.changeset(report, params(%{"starts_at_local" => "2026-10-30T17:00"}), @choices)

    assert Ecto.Changeset.get_field(changeset, :starts_at) == ~U[2026-10-31 00:00:00Z]
  end

  test "a pasted latitude and longitude is the report's pin" do
    changeset =
      SafetyReport.changeset(
        %SafetyReport{},
        params(%{"address" => "49.3652, -123.0371"}),
        @choices
      )

    assert Ecto.Changeset.get_field(changeset, :coordinate) == "49.36520,-123.03710"
  end
end
