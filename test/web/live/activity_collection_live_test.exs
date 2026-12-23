defmodule Web.ActivityCollectionLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  defp listed(lv) do
    lv
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#activity_collection .with-badge a")
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.replace(~r/\A\s*A\d+: /, "") |> String.trim()))
  end

  test "renders activities collection", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()

    {:ok, lv, html} =
      conn
      |> log_in_user(user)
      |> live(~p"/teams/#{team}/activities")

    assert html =~ "Activities"
    assert page_title(lv) =~ "Activities"
  end

  test "Calendar is gray after a team admin's Add activity, and a member's blue button (#1237)",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities")

    assert has_element?(lv, "#activity-add.btn-primary")

    assert has_element?(
             lv,
             ~s{#activity-add + #activity-calendar.btn-secondary[href="/teams/#{team.subdomain}/activities/calendar"]},
             "Calendar"
           )

    %{user: user, team: team} = member_with_login_fixture()
    {:ok, lv, _html} = build_conn() |> log_in_user(user) |> live(~p"/teams/#{team}/activities")

    assert has_element?(lv, "#activity-calendar.btn-primary", "Calendar")
  end

  test "leaves out activities deleted in D4H", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    listed = activity_fixture(team, %{title: "Rope rescue night"})
    activity_fixture(team, %{title: "NO MIT Training", deleted_at: ~U[2026-10-05 06:00:00Z]})

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities")

    assert has_element?(lv, "#activity_collection", listed.title)
    refute has_element?(lv, "#activity_collection", "NO MIT Training")
  end

  test "chore activities have their own tile, with their members' total (#575)", %{conn: conn} do
    %{user: user, team: team} =
      user_with_team_fixture(%{team: %{member_logins: true, chores_enabled: true}})

    activity_fixture(team, %{title: "Board meeting", activity_kind: "event"})
    chore_activity_fixture(team, [90, 30])

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities?when=all")

    assert has_element?(lv, "#activity-tile-event", "1")
    assert has_element?(lv, "#activity-tile-all", "2")
    assert has_element?(lv, "#activity-tile-chores", "1")
    assert has_element?(lv, "#activity_collection", "Chores: Equipment maintenance")

    lv |> element("#activity-tile-chores") |> render_click()

    assert has_element?(lv, "#activity_collection", "Chores: Equipment maintenance")
    assert has_element?(lv, "#activity_collection", "2 hours")
    refute has_element?(lv, "#activity_collection", "Board meeting")
  end

  test "Date: the day, its start and end under it with +1 overnight, and a chore activity's month",
       %{conn: conn} do
    %{user: user, team: team} =
      user_with_team_fixture(%{team: %{member_logins: true, chores_enabled: true}})

    activity_fixture(team, %{
      title: "Overnight search",
      started_at: ~U[2026-09-04 06:00:00Z],
      finished_at: ~U[2026-09-04 09:00:00Z]
    })

    chore_activity_fixture(team, [60], %{
      started_at: ~U[2026-10-01 07:00:00Z],
      finished_at: ~U[2026-10-01 07:00:00Z]
    })

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities?when=all")

    assert has_element?(lv, "#activity_collection td", "Sep 3, 2026")
    assert has_element?(lv, "#activity_collection td .hint", "23:00–02:00")
    assert has_element?(lv, "#activity_collection td .hint sup", "+1")
    assert has_element?(lv, "#activity_collection td", "Oct 2026")
    refute has_element?(lv, "#activity_collection td", "Oct 1, 2026")
  end

  test "Draft follows the title once an unpublished activity has finished, not before",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    now = DateTime.utc_now()

    done =
      activity_fixture(team, %{
        is_published: false,
        started_at: DateTime.add(now, -3, :hour),
        finished_at: DateTime.add(now, -1, :hour)
      })

    coming =
      activity_fixture(team, %{
        is_published: false,
        started_at: DateTime.add(now, 2, :day),
        finished_at: DateTime.add(now, 3, :day)
      })

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities?when=all")

    assert has_element?(lv, "#activity-#{done.id} td .badge", "Draft")
    refute has_element?(lv, "#activity-#{coming.id} td .badge", "Draft")
    refute has_element?(lv, "#activity_collection .marker-more", "Draft")
  end

  test "a coming activity's badge follows its title (#447)", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    starts = DateTime.utc_now() |> DateTime.add(2, :day) |> DateTime.truncate(:second)

    short =
      team
      |> activity_fixture(%{started_at: starts, finished_at: DateTime.add(starts, 2, :hour)})
      |> Ecto.Changeset.change(enough_at: 2)
      |> App.Repo.update!()

    plain =
      activity_fixture(team, %{started_at: starts, finished_at: DateTime.add(starts, 2, :hour)})

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities?when=all")

    assert has_element?(lv, "#activity-#{short.id}-need", "2 more needed")
    refute has_element?(lv, "#activity-#{plain.id}-need")
  end

  test "a team without chores has no Chores tile", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities")

    assert has_element?(lv, "#activity-tile-event")
    refute has_element?(lv, "#activity-tile-chores")
  end

  test "opens on Up to 2 weeks ahead, and When picks Upcoming or Past, each in its order (#835)",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    days = fn n -> DateTime.add(now, n * 86_400, :second) end

    for {title, start, finish} <- [
          {"AGM", 300, 300},
          {"Board meeting", 4, 4},
          {"Rope tech weekend", -20, 1},
          {"Rope rescue night", -3, -3},
          {"Old search", -30, -30}
        ] do
      activity_fixture(team, %{title: title, started_at: days.(start), finished_at: days.(finish)})
    end

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities")

    assert has_element?(
             lv,
             "#activity-filters .filter-menu option[selected]",
             "Up to 2 weeks ahead"
           )

    refute has_element?(lv, "#activity-filters .filter-menu.is-on")

    assert listed(lv) ==
             ["Board meeting", "Rope rescue night", "Rope tech weekend", "Old search"]

    lv |> form("#activity-filters", values: %{when: "upcoming"}) |> render_change()
    assert listed(lv) == ["Rope tech weekend", "Board meeting", "AGM"]

    lv |> form("#activity-filters", values: %{when: "past"}) |> render_change()
    assert listed(lv) == ["Rope rescue night", "Old search"]
  end

  test "the Incidents tile counts every incident it lists, with When untouched", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    for {title, days} <- [{"Overdue kayaker", -900}, {"Missing hiker", -2}] do
      start = DateTime.add(now, days, :day)

      activity_fixture(team, %{
        title: title,
        activity_kind: "incident",
        started_at: start,
        finished_at: DateTime.add(start, 4, :hour)
      })
    end

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities")
    assert has_element?(lv, "#activity-tile-incident", "2")

    lv |> element("#activity-tile-incident") |> render_click()
    assert_patch(lv, ~p"/teams/#{team}/activities?activity=incident")
    assert listed(lv) == ["Missing hiker", "Overdue kayaker"]
  end

  test "the sorted column header says which way it sorts", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    activity_fixture(team)

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities?sort=date")

    assert has_element?(lv, ~s|th[aria-sort="ascending"]|, "Date")
    # The list starts newest first, so its link leaves the sort out.
    assert has_element?(lv, ~s|th[aria-sort] a[href="/teams/#{team.subdomain}/activities"]|)
  end

  test "the draft filter lists only activities D4H hasn't published", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    activity_fixture(team, %{title: "Still a draft", is_published: false})
    activity_fixture(team, %{title: "Already published", is_published: true})

    {:ok, lv, _html} =
      conn
      |> log_in_user(user)
      |> live(~p"/teams/#{team}/activities?status=draft")

    assert has_element?(lv, "#activity_collection", "Still a draft")
    refute has_element?(lv, "#activity_collection", "Already published")
  end

  test "the kind switch counts each kind under the other filters and keeps the Kind column",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()

    activity_fixture(team, %{
      title: "Missing hiker",
      activity_kind: "incident",
      is_published: true
    })

    activity_fixture(team, %{title: "Rope night", activity_kind: "exercise", is_published: true})
    activity_fixture(team, %{title: "Old drill", activity_kind: "exercise", is_published: false})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities?status=published")

    assert has_element?(lv, "#activity-tile-all[aria-current]", "2")
    assert has_element?(lv, "#activity-tile-incident", "1")
    assert has_element?(lv, "#activity-tile-exercise", "1")
    assert has_element?(lv, "#activity-tile-event", "0")
    assert has_element?(lv, "thead th", "Kind")

    lv |> element("#activity-tile-exercise") |> render_click()
    assert has_element?(lv, "#activity_collection", "Rope night")
    refute has_element?(lv, "#activity_collection", "Missing hiker")
    refute has_element?(lv, "#activity_collection", "Old drill")
    # A filter changes the rows, not the columns.
    assert has_element?(lv, "thead th", "Kind")
  end

  test "Enter in the search box filters the list (#333)", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    activity_fixture(team, %{title: "Rope rescue night"})
    activity_fixture(team, %{title: "Board meeting"})

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities")

    lv |> form("#activity-filters", values: %{q: "rope"}) |> render_submit()

    assert_patch(lv)
    assert has_element?(lv, "#activity_collection", "Rope rescue night")
    refute has_element?(lv, "#activity_collection", "Board meeting")
  end

  test "a filter that is on shows in blue, as a chip, and in the Filters count", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    activity_fixture(team, %{title: "Still a draft", is_published: false})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities?status=draft")

    assert has_element?(lv, "#activity-filters .filter-menu.is-on", "Status")
    refute has_element?(lv, "#activity-filters .filter-menu.is-on", "Kind")
    assert has_element?(lv, "#activity-filters .filter-bar-count", "1")
    assert has_element?(lv, "#activity-filters-summary a", "Clear filters")

    lv |> element(".filter-bar-chips a", "Draft") |> render_click()

    assert_patch(lv, ~p"/teams/#{team}/activities")
    refute has_element?(lv, ".filter-bar-chips")
  end

  test "a search shows on the tiles, so the line under the bar keeps only Clear search (#935)",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    activity_fixture(team, %{title: "Rope practice"})
    activity_fixture(team, %{title: "Navigation night"})

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities")
    refute has_element?(lv, "#activity-filters-summary")

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities?q=rope")

    assert has_element?(lv, "#activity-tile-all", "1")
    refute has_element?(lv, "#activity-filters-summary .table-summary-count")
    assert has_element?(lv, "#activity-filters-summary a", "Clear search")
  end

  test "a search nothing matches says so, in place of the table", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    activity_fixture(team, %{title: "Soirée d'été"})
    conn = log_in_user(conn, user)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities?q=soiree")
    assert has_element?(lv, "#activity_collection", "Soirée d'été")
    refute has_element?(lv, "#no-matching-activities")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities?q=zzzz")
    assert has_element?(lv, "#no-matching-activities", "No activities match")
    refute has_element?(lv, "#activity_collection")
  end

  test "Clear shows only while a filter or search is on, and says which", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities")
    refute has_element?(lv, "#activity-filters-summary a", "Clear")

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities?q=rope")

    lv |> element("#activity-filters-summary a", "Clear search") |> render_click()
    assert_patch(lv, ~p"/teams/#{team}/activities")
  end

  describe "Save as report (#784)" do
    test "team admins get it, with the list's picks; members don't", %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture()

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities?activity=exercise")

      assert lv |> element("#activity-save-report") |> render() =~ "list=activities"
      assert lv |> element("#activity-save-report") |> render() =~ "activity=exercise"
      assert has_element?(lv, "#activity-report-actions", "This list is a report")

      assert lv |> element("#activity-csv") |> render() =~
               "reports/activities/csv?activity=exercise"

      %{team: team, user: member_user} = member_with_login_fixture()

      {:ok, lv, _html} =
        build_conn() |> log_in_user(member_user) |> live(~p"/teams/#{team}/activities")

      refute has_element?(lv, "#activity-save-report")
      refute has_element?(lv, "#activity-csv")
      refute has_element?(lv, "#activity-add")
    end

    test "Download CSV gives the list's rows with its picks", %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture()
      activity_fixture(team, %{title: "Rope rescue training", activity_kind: "exercise"})
      activity_fixture(team, %{title: "Overdue kayaker", activity_kind: "incident"})

      csv =
        conn
        |> log_in_user(user)
        |> get(~p"/teams/#{team}/reports/activities/csv?activity=exercise")
        |> response(200)

      assert csv =~ "Rope rescue training"
      refute csv =~ "Overdue kayaker"
    end

    test "opens New report with the list's text, named for the picks", %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture()
      activity_fixture(team, %{title: "Rope night", activity_kind: "exercise"})

      {:ok, lv, _html} =
        conn
        |> log_in_user(user)
        |> live(~p"/teams/#{team}/reports/new?list=activities&activity=exercise&q=rope")

      assert has_element?(lv, ~s|#report_name[value="Activities: Exercises, rope"]|)
      assert lv |> element("#report_query") |> render() =~ "switch activity"
      assert has_element?(lv, "#report-preview", "Rope night")
    end
  end
end
