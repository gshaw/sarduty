defmodule App.Operation.RefreshD4HData.UpsertSafetyReportsTest do
  use App.DataCase

  import App.DataFixtures

  alias App.Adapter.D4H
  alias App.Model.SafetyReport
  alias App.Model.SafetyReportCategory
  alias App.Model.SafetyReportSeverity
  alias App.Operation.RefreshD4HData.UpsertSafetyReports
  alias App.Operation.SaveSafetyReport
  alias App.SafetyReportStub

  defp stub(lists), do: Req.Test.stub(D4H, &SafetyReportStub.answer(&1, lists))

  defp run(team),
    do: team |> D4H.build_context_from_team() |> UpsertSafetyReports.call(team)

  defp reports(team),
    do: SafetyReport |> where(team_id: ^team.id) |> order_by(:d4h_safety_report_id) |> Repo.all()

  setup do
    team = team_fixture(%{d4h_access_key: "key", safety_reports_enabled: true})
    %{team: team}
  end

  test "copies the categories, severities and reports, and keeps each local id on the next",
       %{team: team} do
    activity = activity_fixture(team, %{d4h_activity_id: 9001})
    other_team = team_fixture()
    theirs = safety_report_fixture(other_team, %{d4h_safety_report_id: 1})

    stub(%{
      "health-safety-categories" => [SafetyReportStub.category(1, "Near Miss")],
      "health-safety-severities" => [SafetyReportStub.severity(2, "Minor")],
      "health-safety-reports" => [
        SafetyReportStub.report(1),
        SafetyReportStub.report(2, %{"approvedAt" => nil}),
        SafetyReportStub.report(3, %{
          "targetResource" => %{"id" => 9001, "resourceType" => "Incident"},
          "customFieldValues" => [%{"customField" => %{"id" => 77}, "value" => "Before"}]
        }),
        SafetyReportStub.report(4, %{
          "targetResource" => %{"id" => 424_242, "resourceType" => "Exercise"}
        })
      ]
    })

    assert run(team).d4h_safety_reports

    assert [%{title: "Near Miss"}] =
             SafetyReportCategory |> where(team_id: ^team.id) |> Repo.all()

    assert [%{title: "Minor", score: 2}] =
             SafetyReportSeverity |> where(team_id: ^team.id) |> Repo.all()

    assert [first, second, third, fourth] = reports(team)
    assert {first.status, second.status} == {:accepted, :waiting}
    assert third.activity_id == activity.id
    assert third.custom_values == %{"77" => "Before"}
    assert fourth.activity_id == nil

    # One gone, one newly approved, and one with a field's value changed.
    stub(%{
      "health-safety-categories" => [SafetyReportStub.category(1, "Near Miss")],
      "health-safety-severities" => [SafetyReportStub.severity(2, "Minor")],
      "health-safety-reports" => [
        SafetyReportStub.report(2),
        SafetyReportStub.report(3, %{
          "targetResource" => %{"id" => 9001, "resourceType" => "Incident"},
          "customFieldValues" => [%{"customField" => %{"id" => 77}, "value" => "After"}]
        }),
        SafetyReportStub.report(4)
      ]
    })

    run(team)

    assert [second_again, third_again, _fourth] = reports(team)
    assert second_again.id == second.id
    assert second_again.status == :accepted
    assert third_again.id == third.id
    assert third_again.custom_values == %{"77" => "After"}
    refute Repo.get(SafetyReport, first.id)
    assert Repo.reload(theirs)
  end

  test "a 403 from any of the three lists keeps the reports and turns D4H off",
       %{team: team} do
    kept = safety_report_fixture(team)

    for list <- ~w(health-safety-categories health-safety-severities health-safety-reports) do
      team = team |> Ecto.Changeset.change(d4h_safety_reports: true) |> Repo.update!()
      stub(%{list => 403})

      refute run(team).d4h_safety_reports
      refute Repo.reload!(team).d4h_safety_reports
      assert Repo.reload(kept)
    end
  end

  # An accept writes the report, then its files, then the approval; the copy saved in
  # between would duplicate or delete the report being accepted (#1152).
  test "waits while a send holds the team's safety reports", %{team: team} do
    stub(%{
      "health-safety-categories" => [],
      "health-safety-severities" => [],
      "health-safety-reports" => [SafetyReportStub.report(1)]
    })

    test = self()

    holder =
      spawn(fn ->
        SaveSafetyReport.team_locked(team, fn ->
          send(test, :held)
          receive do: (:go -> :ok)
        end)
      end)

    assert_receive :held
    copy = Task.async(fn -> run(team) end)
    refute Task.yield(copy, 200)
    assert reports(team) == []

    send(holder, :go)
    Task.await(copy)
    assert [_report] = reports(team)
  end
end
