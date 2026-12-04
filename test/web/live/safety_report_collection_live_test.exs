defmodule Web.SafetyReportCollectionLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Repo

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    team = team |> Ecto.Changeset.change(safety_reports_enabled: true) |> Repo.update!()
    %{conn: log_in_user(conn, user), team: team}
  end

  test "lists the accepted reports, newest first, one with no date last",
       %{conn: conn, team: team} do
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

    for path <- [
          ~p"/teams/#{team}/safety-reports",
          ~p"/teams/#{team}/safety-reports?view=accepted"
        ] do
      {:ok, lv, _html} = live(conn, path)

      ids =
        lv
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#safety-reports tr[id]")
        |> LazyHTML.attribute("id")

      assert ids == Enum.map([newer, older, undated], &"safety-report-#{&1.id}")
      refute has_element?(lv, "#safety-report-#{waiting.id}")
      assert has_element?(lv, "#safety-report-#{older.id}", "Near Miss · Minor")
      assert has_element?(lv, "#safety-report-#{older.id} a", "Missing hiker")

      cut = String.duplicate("a", 79) <> "…"
      assert has_element?(lv, "#safety-report-#{newer.id}-link", cut)
    end
  end

  test "says so when there are none", %{conn: conn, team: team} do
    safety_report_fixture(team, %{status: :waiting})
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports")

    assert has_element?(lv, "#safety-reports-empty", "No accepted safety reports")

    assert has_element?(
             lv,
             "#safety-reports-empty",
             "A report shows here once it is approved in D4H."
           )
  end

  test "is not found while they're off", %{conn: conn, team: team} do
    team |> Ecto.Changeset.change(safety_reports_enabled: false) |> Repo.update!()
    assert_error_sent 404, fn -> get(conn, ~p"/teams/#{team}/safety-reports") end
  end
end
