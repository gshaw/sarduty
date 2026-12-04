defmodule App.Adapter.D4H.SafetyReportTest do
  use ExUnit.Case, async: true

  alias App.Adapter.D4H.SafetyReport
  alias App.SafetyReportStub

  test "an approvedAt of 1970 is approved, and null is not" do
    approved = SafetyReportStub.report(1)
    waiting = SafetyReportStub.report(1, %{"approvedAt" => nil})

    assert SafetyReport.build(approved).approved
    refute SafetyReport.build(waiting).approved
  end

  test "reads every part of a report, its texts as sent" do
    record =
      SafetyReportStub.report(670, %{
        "description" => "First line\n<b>second</b>",
        "cause" => "Wet rock",
        "measures" => "Splinted, walked out",
        "address" => %{"street" => "Rice Lake Rd", "town" => "North Vancouver", "region" => "BC"},
        "location" => %{"type" => "Point", "coordinates" => [-123.0371, 49.3652]},
        "targetResource" => %{"id" => 9001, "resourceType" => "Incident"},
        "category" => %{"id" => 3},
        "severity" => %{"id" => 4},
        "customFieldValues" => [
          %{"customField" => %{"id" => 77}, "value" => "Team leader"},
          %{"customField" => %{"id" => 78}, "value" => nil}
        ]
      })

    assert %SafetyReport{
             d4h_safety_report_id: 670,
             approved: true,
             starts_at: ~U[2026-10-30 23:20:00Z],
             description: "First line\n<b>second</b>",
             cause: "Wet rock",
             measures: "Splinted, walked out",
             address: "Rice Lake Rd, North Vancouver, BC",
             coordinate: {49.3652, -123.0371},
             d4h_activity_id: 9001,
             d4h_category_id: 3,
             d4h_severity_id: 4,
             custom_values: %{"77" => "Team leader"}
           } = SafetyReport.build(record)
  end

  test "a report with no date, no place, and no activity builds with none" do
    record =
      SafetyReportStub.report(1, %{"startsAt" => nil, "description" => "", "category" => nil})

    report = SafetyReport.build(record)

    assert %SafetyReport{
             starts_at: nil,
             description: nil,
             address: nil,
             coordinate: nil,
             d4h_activity_id: nil,
             d4h_category_id: nil
           } = report
  end
end
