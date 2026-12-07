defmodule App.Operation.SendSafetyReportTest do
  use ExUnit.Case, async: true

  alias App.Model.Activity
  alias App.Model.ChangeSetRow
  alias App.Model.CustomField
  alias App.Model.Member
  alias App.Model.SafetyReport
  alias App.Model.SafetyReportFile
  alias App.Operation.SendSafetyReport

  defp report(attrs) do
    struct!(
      %SafetyReport{
        status: :waiting,
        starts_at: ~U[2026-10-30 23:20:00Z],
        d4h_category_id: 11,
        d4h_severity_id: 22,
        description: "A rock came down the slope.",
        activity: nil,
        files: []
      },
      attrs
    )
  end

  defp actions(rows), do: Enum.map(rows, & &1.action)

  test "accepting a new report creates it, attaches each file, then approves it" do
    files = [%SafetyReportFile{id: 1}, %SafetyReportFile{id: 2, file_name: "slope.pdf"}]
    rows = %{files: files} |> report() |> SendSafetyReport.accept_rows()

    assert actions(rows) == [
             :create_safety_report,
             :attach_safety_report_document,
             :attach_safety_report_document,
             :approve_safety_report
           ]

    assert rows |> tl() |> Enum.all?(& &1.new_value["created_in_set"])
    assert rows |> Enum.slice(1, 2) |> Enum.map(& &1.new_value["file_id"]) == [1, 2]
    assert Enum.at(rows, 2).new_value["file_name"] == "slope.pdf"
    assert List.last(rows).new_value["approved"] == true
  end

  test "sending again skips what D4H already has" do
    files = [%SafetyReportFile{id: 1, d4h_document_id: 90}, %SafetyReportFile{id: 2}]

    rows =
      %{d4h_safety_report_id: 700, files: files} |> report() |> SendSafetyReport.accept_rows()

    assert actions(rows) == [:attach_safety_report_document, :approve_safety_report]
    assert Enum.all?(rows, &(&1.d4h_record_id == 700))
    refute Enum.any?(rows, & &1.new_value["created_in_set"])
  end

  test "a change sends only what changed, and an activity's type with its id" do
    old = report(%{d4h_safety_report_id: 700})
    activity = %Activity{id: 5, activity_kind: "exercise", d4h_activity_id: 400}
    new = %{old | description: "More detail.", activity_id: 5, activity: activity}

    assert [%ChangeSetRow{action: :update_safety_report, d4h_record_id: 700} = row] =
             SendSafetyReport.change_rows(old, new)

    assert row.new_value == %{
             "description" => "More detail.",
             "activity_id" => 5,
             "target_kind" => "exercise",
             "d4h_activity_id" => 400
           }

    assert row.old_value["description"] == "A rock came down the slope."
  end

  test "a change to an accepted report unapproves it first and approves it after" do
    old = report(%{status: :accepted, d4h_safety_report_id: 700})
    rows = SendSafetyReport.change_rows(old, %{old | cause: "Rain"})

    assert actions(rows) ==
             [:unapprove_safety_report, :update_safety_report, :approve_safety_report]

    assert hd(rows).new_value == %{"approved" => false}
    assert SendSafetyReport.change_rows(old, old) == []
  end

  test "a change sends only the answers that changed, nil for one taken away" do
    old =
      report(%{
        d4h_safety_report_id: 700,
        custom_values: %{"1" => "a", "2" => [3], "4" => "same"}
      })

    new = %{old | custom_values: %{"1" => "b", "4" => "same", "5" => "new"}}

    assert [row] = SendSafetyReport.change_rows(old, new)
    assert row.new_value == %{"custom_values" => %{"1" => "b", "2" => nil, "5" => "new"}}
    assert row.old_value == %{"custom_values" => %{"1" => "a", "2" => [3], "5" => nil}}
  end

  test "Accept sends the answers it has, the team admin's, and SAR Duty's" do
    fields = [
      %CustomField{d4h_custom_field_id: 1, filled_by: :reporter},
      %CustomField{d4h_custom_field_id: 2},
      %CustomField{d4h_custom_field_id: 3, filled_by: :reporter_name, field_type: "text"},
      %CustomField{d4h_custom_field_id: 4, filled_by: :accepter_email, field_type: "text"}
    ]

    report =
      report(%{
        member: %Member{name: "Cameron Ruiz"},
        custom_values: %{"1" => "Team Leader", "3" => "Old name"}
      })

    user = %App.Accounts.User{email: "alex@example.com"}

    # A reporter's answer isn't the team admin's to change here.
    answers = %{"1" => "Changed", "2" => " Yes "}

    assert SendSafetyReport.accept_values(report, fields, user, answers: answers, member: nil) ==
             %{
               "1" => "Team Leader",
               "2" => "Yes",
               "3" => "Cameron Ruiz",
               "4" => "alex@example.com"
             }
  end

  test "a file D4H never got, because the store lost it, is named" do
    attach = %ChangeSetRow{
      action: :attach_safety_report_document,
      status: :applied,
      new_value: %{"file_id" => 1, "file_name" => "slope.pdf"}
    }

    sent = %{attach | d4h_record_id: 90, new_value: %{"file_name" => "map.png"}}
    report = report(%{change_set: %App.Model.ChangeSet{rows: [attach, sent]}})
    assert SafetyReport.lost_files(report) == ["slope.pdf"]
    assert %{change_set: nil} |> report() |> SafetyReport.lost_files() == []
  end

  test "it's done only when every row went" do
    assert SendSafetyReport.outcome([%ChangeSetRow{status: :applied}]) == :done

    assert SendSafetyReport.outcome([
             %ChangeSetRow{status: :applied},
             %ChangeSetRow{status: :failed, error: "D4H said no."}
           ]) == {:stopped, "D4H said no."}

    assert {:stopped, _} = SendSafetyReport.outcome([%ChangeSetRow{status: :proposed}])
  end
end
