defmodule Web.SafetyReportLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Repo

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    team = team |> Ecto.Changeset.change(safety_reports_enabled: true) |> Repo.update!()
    %{conn: log_in_user(conn, user), team: team}
  end

  test "shows its facts, its texts as typed, and its fields", %{conn: conn, team: team} do
    category = safety_report_category_fixture(team, %{title: "Near Miss"})
    severity = safety_report_severity_fixture(team, %{title: "Minor"})
    activity = activity_fixture(team, %{title: "Missing hiker", ref_id: "CR-4113"})
    bundle = custom_field_bundle_fixture(team, %{target: "safety_report", title: "EMBC"})
    loose = custom_field_fixture(team, %{target: "safety_report", title: "Position"})

    restricted =
      custom_field_fixture(team, %{
        target: "safety_report",
        title: "Form 7 sent",
        restricted: true,
        bundle_id: bundle.id
      })

    empty = custom_field_fixture(team, %{target: "safety_report", title: "Sent to"})

    archived =
      custom_field_fixture(team, %{
        target: "safety_report",
        title: "Old question",
        archived_at: ~U[2026-01-01 00:00:00Z]
      })

    report =
      safety_report_fixture(team, %{
        starts_at: ~U[2026-10-30 23:20:00Z],
        d4h_category_id: category.d4h_category_id,
        d4h_severity_id: severity.d4h_severity_id,
        activity_id: activity.id,
        address: "Rice Lake Rd, North Vancouver",
        coordinate: "49.3652,-123.0371",
        description: "First line\n<b>second</b>",
        cause: "Wet rock",
        measures: nil,
        custom_values: %{
          to_string(loose.d4h_custom_field_id) => "Team leader",
          to_string(restricted.d4h_custom_field_id) => "Yes",
          to_string(archived.d4h_custom_field_id) => "Hidden"
        }
      })

    {:ok, lv, html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}")

    assert has_element?(lv, "h1", "Near Miss, Oct 30, 2026")
    assert has_element?(lv, "#safety-report-status", "Accepted")
    assert has_element?(lv, "#safety-report-when", "Fri Oct 30, 2026, 16:20")
    assert has_element?(lv, "#safety-report-category", "Near Miss")
    assert has_element?(lv, "#safety-report-severity", "Minor")
    assert has_element?(lv, "#safety-report-activity a", "Missing hiker")
    assert has_element?(lv, "#safety-report-activity", "CR-4113")
    assert has_element?(lv, "#safety-report-where", "Rice Lake Rd, North Vancouver")
    assert has_element?(lv, "#safety-report-maps")

    assert has_element?(lv, "#safety-report-description h2", "What happened")
    assert html =~ "First line\n&lt;b&gt;second&lt;/b&gt;"
    refute has_element?(lv, "#safety-report-description b")
    assert has_element?(lv, "#safety-report-cause", "Wet rock")
    refute has_element?(lv, "#safety-report-measures")

    assert has_element?(lv, "#safety-report-fields h2", "Fields")
    assert has_element?(lv, "#safety-report-fields h2", "EMBC")

    assert has_element?(
             lv,
             "#safety-report-field-values-#{loose.d4h_custom_field_id}",
             "Team leader"
           )

    assert has_element?(
             lv,
             "#safety-report-field-values-#{restricted.d4h_custom_field_id}",
             "Yes"
           )

    refute has_element?(lv, "#safety-report-field-values-#{empty.d4h_custom_field_id}")
    refute has_element?(lv, "#safety-report-field-values-#{archived.d4h_custom_field_id}")
  end

  test "leaves out the facts it has nothing for", %{conn: conn, team: team} do
    category = safety_report_category_fixture(team, %{title: "Near Miss"})

    report =
      safety_report_fixture(team, %{starts_at: nil, d4h_category_id: category.d4h_category_id})

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}")

    assert has_element?(lv, "h1", "Near Miss")
    refute has_element?(lv, "h1", ",")

    for fact <- ~w(when severity activity where) do
      refute has_element?(lv, "#safety-report-#{fact}")
    end

    refute has_element?(lv, "#safety-report-fields")

    gone = safety_report_fixture(team, %{d4h_category_id: 999_999})
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{gone.id}")
    assert has_element?(lv, "h1", "Safety report, Oct 30, 2026")
  end

  test "a waiting report is not found", %{conn: conn, team: team} do
    report = safety_report_fixture(team, %{status: :waiting})
    assert_error_sent 404, fn -> get(conn, ~p"/teams/#{team}/safety-reports/#{report.id}") end
  end

  test "a member never opens either page" do
    %{team: team, user: user} = member_with_login_fixture()
    team = team |> Ecto.Changeset.change(safety_reports_enabled: true) |> Repo.update!()
    report = safety_report_fixture(team)
    conn = log_in_user(build_conn(), user)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}")
    refute has_element?(lv, "#side-nav-safety-reports")

    for path <- [
          ~p"/teams/#{team}/safety-reports",
          ~p"/teams/#{team}/safety-reports/#{report.id}"
        ] do
      assert_error_sent 404, fn -> get(conn, path) end
    end
  end
end
