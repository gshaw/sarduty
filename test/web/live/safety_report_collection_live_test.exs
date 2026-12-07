defmodule Web.SafetyReportCollectionLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.SafetyReport
  alias App.Repo

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()

    team =
      team
      |> Ecto.Changeset.change(safety_reports_enabled: true, member_logins: true)
      |> Repo.update!()

    %{conn: log_in_user(conn, user), user: user, team: team}
  end

  defp row_ids(lv, table) do
    lv
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("##{table} tr[id]")
    |> LazyHTML.attribute("id")
  end

  test "a team admin opens on Waiting, oldest first, with who wrote each", %{
    conn: conn,
    team: team
  } do
    cameron = member_fixture(team, %{name: "Cameron Ruiz"})
    jordan = member_fixture(team, %{name: "Jordan Lee"})

    first =
      safety_report_fixture(team, %{
        status: :waiting,
        d4h_safety_report_id: nil,
        member_id: cameron.id,
        inserted_at: ~U[2026-10-30 23:00:00.000000Z]
      })

    second =
      safety_report_fixture(team, %{
        status: :waiting,
        d4h_safety_report_id: nil,
        member_id: jordan.id,
        inserted_at: ~U[2026-10-31 01:00:00.000000Z]
      })

    from_d4h = safety_report_fixture(team, %{status: :waiting})
    safety_report_fixture(team, %{status: :accepted})

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports")

    assert has_element?(lv, "#side-nav-safety-reports[aria-current=page]")
    assert has_element?(lv, "#safety-report-write", "Write a report")
    assert has_element?(lv, "#safety-reports-view-waiting", "3")
    assert has_element?(lv, "#safety-reports-view-accepted", "1")
    assert has_element?(lv, "#safety-reports-view-declined", "0")
    assert has_element?(lv, "#safety-reports-view-yours", "0")

    assert row_ids(lv, "waiting-safety-reports") ==
             Enum.map([first, second, from_d4h], &"safety-report-#{&1.id}")

    assert has_element?(lv, "#safety-report-#{first.id}", "Cameron Ruiz")
    assert has_element?(lv, "#safety-report-#{from_d4h.id}", "Written in D4H")
  end

  test "Accepted lists them newest first, one with no date last", %{conn: conn, team: team} do
    category = safety_report_category_fixture(team, %{title: "Near Miss"})
    severity = safety_report_severity_fixture(team, %{title: "Minor"})
    activity = activity_fixture(team, %{title: "Missing hiker"})

    older =
      safety_report_fixture(team, %{
        starts_at: ~U[2026-09-01 18:00:00Z],
        d4h_category_id: category.d4h_category_id,
        d4h_severity_id: severity.d4h_severity_id,
        activity_id: activity.id
      })

    newer =
      safety_report_fixture(team, %{
        starts_at: ~U[2026-10-30 23:20:00Z],
        description: String.duplicate("a", 200)
      })

    undated = safety_report_fixture(team, %{starts_at: nil})
    waiting = safety_report_fixture(team, %{status: :waiting})

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports?view=accepted")

    assert row_ids(lv, "accepted-safety-reports") ==
             Enum.map([newer, older, undated], &"safety-report-#{&1.id}")

    refute has_element?(lv, "#safety-report-#{waiting.id}")
    assert has_element?(lv, "#safety-report-#{older.id}", "Near Miss · Minor")
    assert has_element?(lv, "#safety-report-#{older.id} a", "Missing hiker")

    cut = String.duplicate("a", 79) <> "…"
    assert has_element?(lv, "#safety-report-#{newer.id}-link", cut)
  end

  test "one written in D4H names who wrote it from the reporter's name field (shot J1)",
       %{conn: conn, team: team} do
    field =
      custom_field_fixture(team, %{
        target: "safety_report",
        title: "Report compiled by",
        filled_by: :reporter_name
      })

    report =
      safety_report_fixture(team, %{
        custom_values: %{Integer.to_string(field.d4h_custom_field_id) => "Jordan Lee"}
      })

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports?view=accepted")
    assert has_element?(lv, "#safety-report-#{report.id}-reporter", "Jordan Lee")
    refute has_element?(lv, "#safety-report-#{report.id}-reporter", "Written in D4H")
  end

  test "says so when there are none", %{conn: conn, team: team} do
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports?view=accepted")
    assert has_element?(lv, "#no-accepted-safety-reports", "No accepted safety reports")
  end

  test "a member sees only their own, and deletes a declined one" do
    %{team: team, member: member, user: user} = member_with_login_fixture()
    team = team |> Ecto.Changeset.change(safety_reports_enabled: true) |> Repo.update!()
    conn = log_in_user(build_conn(), user)
    other = member_fixture(team)

    waiting =
      safety_report_fixture(team, %{
        status: :waiting,
        d4h_safety_report_id: nil,
        member_id: member.id
      })

    declined =
      safety_report_fixture(team, %{
        status: :declined,
        d4h_safety_report_id: nil,
        member_id: member.id,
        decided_at: ~U[2026-10-23 18:00:00.000000Z],
        decline_reason: "Jordan sent one on the same ice."
      })

    accepted = safety_report_fixture(team, %{member_id: member.id})
    theirs = safety_report_fixture(team, %{status: :waiting, member_id: other.id})

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports")

    assert has_element?(lv, "#side-nav-safety-reports")
    refute has_element?(lv, "#safety-reports-switch")
    assert has_element?(lv, ".lead", "Only you and team admins see your reports.")
    refute has_element?(lv, "#safety-report-#{theirs.id}")
    assert has_element?(lv, "#safety-report-#{waiting.id}", "Waiting")
    assert has_element?(lv, "#safety-report-change-#{waiting.id}")
    refute has_element?(lv, "#safety-report-change-#{accepted.id}")
    assert has_element?(lv, "#safety-report-#{declined.id}", "Jordan sent one on the same ice.")

    lv |> element("#safety-report-delete-#{declined.id}") |> render_click()
    refute Repo.get(SafetyReport, declined.id)
    refute has_element?(lv, "#safety-report-#{declined.id}")

    assert_error_sent 404, fn -> get(conn, ~p"/teams/#{team}/safety-reports?view=waiting") end
  end

  test "is not found while they're off", %{conn: conn, team: team} do
    team |> Ecto.Changeset.change(safety_reports_enabled: false) |> Repo.update!()
    assert_error_sent 404, fn -> get(conn, ~p"/teams/#{team}/safety-reports") end
  end

  test "Accepted says when each was accepted in SAR Duty, and by whom (shot J2)",
       %{conn: conn, team: team, user: user} do
    me = Repo.get_by!(App.Model.Member, team_id: team.id, email: user.email)

    ours =
      safety_report_fixture(team, %{
        decided_by_user_id: user.id,
        decided_at: ~U[2026-10-31 18:00:00.000000Z]
      })

    theirs = safety_report_fixture(team)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports?view=accepted")
    assert has_element?(lv, "#safety-report-#{ours.id}-accepted", "Oct 31, 2026")
    assert has_element?(lv, "#safety-report-#{ours.id}-accepted", me.name)
    refute has_element?(lv, "#safety-report-#{theirs.id}-accepted")
    refute has_element?(lv, "#waiting-safety-reports")
  end
end
