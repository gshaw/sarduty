defmodule Web.MilestoneCollectionLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    %{conn: log_in_user(conn, user), team: team}
  end

  defp attend_incident(team, member, title, days_ago) do
    starts = DateTime.utc_now() |> DateTime.add(-days_ago, :day) |> DateTime.truncate(:second)

    activity =
      activity_fixture(team, %{title: title, activity_kind: "incident", started_at: starts})

    attendance_fixture(activity, member, %{
      started_at: starts,
      finished_at: DateTime.add(starts, 3600)
    })
  end

  test "lists the last 90 days' milestones, and a member's over all time", %{
    conn: conn,
    team: team
  } do
    sam = member_fixture(team, %{name: "Sam Rivera", joined_at: ~U[2026-01-01 00:00:00Z]})
    alex = member_fixture(team, %{name: "Alex Chen", joined_at: ~U[2026-01-01 00:00:00Z]})
    attend_incident(team, sam, "Missing hiker", 10)
    attend_incident(team, alex, "Overdue skier", 200)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/milestones")
    assert has_element?(lv, "#milestones-#{sam.id}-incidents-1", "Missing hiker")
    refute has_element?(lv, "#milestones-#{alex.id}-incidents-1")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/milestones?member=#{alex.id}&when=all")
    assert has_element?(lv, "#milestones-#{alex.id}-incidents-1", "First incident")
    refute has_element?(lv, "#milestones-#{sam.id}-incidents-1")
  end

  test "the kind switch counts each kind and keeps the member and period",
       %{conn: conn, team: team} do
    sam = member_fixture(team, %{joined_at: ~U[2024-01-01 20:00:00Z]})
    attend_incident(team, sam, "Missing hiker", 10)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/milestones?member=#{sam.id}&when=all")
    assert has_element?(lv, "#milestone-tile-all", "Milestones")
    assert has_element?(lv, "#milestone-tile-incidents .icon-life-buoy")
    assert has_element?(lv, "#milestone-tile-years .icon-cake")
    assert has_element?(lv, "#milestones-#{sam.id}-incidents-1 .icon-life-buoy")
    assert has_element?(lv, "#milestone-tile-incidents", "1")
    assert has_element?(lv, "#milestone-tile-all[aria-current]")

    lv |> element("#milestone-tile-incidents") |> render_click()
    assert_patch(lv, ~p"/teams/#{team}/milestones?kind=incidents&member=#{sam.id}&when=all")
    assert has_element?(lv, "#milestones-#{sam.id}-incidents-1")
    refute has_element?(lv, "#milestones-#{sam.id}-years-1")
  end

  test "leaves out members who left, and other teams'", %{conn: conn, team: team} do
    gone = member_fixture(team, %{left_at: ~U[2026-01-01 00:00:00Z]})
    attend_incident(team, gone, "Missing hiker", 400)
    other = team_fixture()
    attend_incident(other, member_fixture(other), "Elsewhere", 10)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/milestones?when=all")
    assert has_element?(lv, "#no-milestones")
  end

  test "years on the team leave out away periods, on the team page and in the sidebar",
       %{conn: conn, team: team} do
    sam = member_fixture(team, %{joined_at: ~U[2024-01-01 20:00:00Z]})
    # 214 days away moves 1 year from Jan 1, 2025 to Aug 3, 2025.
    away_period_fixture(sam, ~D[2024-06-01], ~D[2024-12-31])
    other = member_fixture(team, %{joined_at: ~U[2024-01-01 20:00:00Z]})

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/milestones?when=all")
    assert has_element?(lv, "#milestones-#{sam.id}-years-1", "Aug 3, 2025")
    assert has_element?(lv, "#milestones-#{other.id}-years-1", "Jan 1, 2025")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{sam.id}")
    assert has_element?(lv, "#member-milestones", "August 3, 2025")
  end

  test "the member sidebar shows the latest and links to the rest", %{conn: conn, team: team} do
    sam = member_fixture(team, %{joined_at: ~U[2024-01-01 00:00:00Z]})
    attend_incident(team, sam, "Missing hiker", 10)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{sam.id}")
    assert has_element?(lv, "#member-milestones", "First incident")

    assert has_element?(
             lv,
             ~s|.action-list #member-milestones-all[href="/teams/#{team.subdomain}/milestones?member=#{sam.id}&when=all"]|,
             "All 2 milestones"
           )

    nobody = member_fixture(team, %{joined_at: DateTime.utc_now() |> DateTime.truncate(:second)})
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{nobody.id}")
    assert has_element?(lv, "#member-milestones", "None")
  end

  # The page lists current members only, so a retired member's link would open everyone's.
  test "a retired member's sidebar lists their milestones with no link to the page",
       %{conn: conn, team: team} do
    gone =
      member_fixture(team, %{
        joined_at: ~U[2020-01-01 20:00:00Z],
        left_at: ~U[2026-01-01 00:00:00Z]
      })

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{gone.id}")
    assert has_element?(lv, "#member-milestones", "5 years on the team")
    refute has_element?(lv, "#member-milestones-all")
  end

  # Built from attendance members see already (#440).
  test "a member sees every member's milestones", %{conn: conn} do
    %{team: team, user: user} = member_with_login_fixture()
    sam = member_fixture(team, %{name: "Sam Rivera", joined_at: ~U[2026-01-01 00:00:00Z]})
    attend_incident(team, sam, "Missing hiker", 10)

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/milestones")
    assert has_element?(lv, "#milestones-#{sam.id}-incidents-1", "Missing hiker")
    assert has_element?(lv, "#side-nav-milestones[aria-current=page]")
  end

  test "two members' milestones on one day: members by name, each one's year before their hours",
       %{conn: conn, team: team} do
    start = DateTime.utc_now() |> DateTime.add(-60) |> DateTime.truncate(:second)

    joined =
      start
      |> DateTime.shift_zone!(team.timezone)
      |> DateTime.to_date()
      |> Date.shift(year: -1)
      |> DateTime.new!(~T[12:00:00], team.timezone)
      |> DateTime.shift_zone!("Etc/UTC")

    bo = member_fixture(team, %{name: "Bo Lee", joined_at: joined})
    ann = member_fixture(team, %{name: "Ann Park", joined_at: joined})

    search =
      activity_fixture(team, %{
        title: "Long search",
        started_at: start,
        finished_at: DateTime.add(start, 100 * 3600)
      })

    for member <- [bo, ann], do: attendance_fixture(search, member)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/milestones")

    ids =
      lv
      |> render()
      |> Floki.parse_document!()
      |> Floki.find("#milestones tr[id]")
      |> Enum.flat_map(&Floki.attribute(&1, "id"))

    assert ids == [
             "milestones-#{ann.id}-years-1",
             "milestones-#{ann.id}-hours-100",
             "milestones-#{bo.id}-years-1",
             "milestones-#{bo.id}-hours-100"
           ]

    conn = get(conn, ~p"/teams/#{team}/reports/milestones/csv")

    assert [_header, ann_year, ann_hours, bo_year, bo_hours] =
             conn.resp_body |> String.trim() |> String.split(~r/\r?\n/)

    assert ann_year =~ "Ann Park,1 year on the team"
    assert ann_hours =~ "Ann Park,100 hours"
    assert bo_year =~ "Bo Lee,1 year on the team"
    assert bo_hours =~ "Bo Lee,100 hours"
  end

  test "a year with anniversaries and no activities keeps its pick, on the page and in the CSV",
       %{conn: conn, team: team} do
    sam = member_fixture(team, %{name: "Sam Rivera", joined_at: ~U[2015-06-01 20:00:00Z]})

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/milestones?when=2020")
    assert has_element?(lv, "#milestones-#{sam.id}-years-5")
    refute has_element?(lv, "#milestones-#{sam.id}-years-10")

    assert has_element?(
             lv,
             ~s|#milestone-csv[href="/teams/#{team.subdomain}/reports/milestones/csv?when=2020"]|
           )

    conn = get(conn, ~p"/teams/#{team}/reports/milestones/csv?when=2020")
    assert [_header, row] = conn.resp_body |> String.trim() |> String.split(~r/\r?\n/)
    assert row =~ "Sam Rivera,5 years on the team"
  end

  test "a team admin can save it as a report, with the picks; a member can't",
       %{conn: conn, team: team} do
    sam = member_fixture(team, %{joined_at: ~U[2024-01-01 20:00:00Z]})

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/milestones?member=#{sam.id}&when=all")

    assert has_element?(
             lv,
             ~s|#milestone-save-report[href="/teams/#{team.subdomain}/reports/new?list=milestones&member=#{sam.id}&when=all"]|
           )

    assert has_element?(
             lv,
             ~s|#milestone-csv[href="/teams/#{team.subdomain}/reports/milestones/csv?member=#{sam.id}&when=all"]|
           )

    %{team: team, user: user} = member_with_login_fixture()
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/milestones")
    refute has_element?(lv, "#milestone-save-report")
    refute has_element?(lv, "#milestone-csv")
  end
end
