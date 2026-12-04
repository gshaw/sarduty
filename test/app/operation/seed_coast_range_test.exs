defmodule App.Operation.SeedCoastRangeTest do
  use App.DataCase, async: false

  alias App.Model.SafetyReport
  alias App.Operation.SeedCoastRange

  # A report row links its activity by key, so a mockup can seed the reports too.
  test "the cast with safety reports goes into a database" do
    rows = App.CoastRange.build(DateTime.utc_now(), safety_reports: true)
    inserted = SeedCoastRange.insert(App.Repo, rows, %{safety_reports_enabled: true})

    reports = for {{:safety_report, _id}, %SafetyReport{} = r} <- inserted, do: r
    assert length(reports) == 4
    assert Enum.count(reports, & &1.activity_id) == 3

    assert Repo.aggregate(App.Model.Activity, :count) ==
             Enum.count(rows, &(elem(&1, 0) == :activity))
  end
end
