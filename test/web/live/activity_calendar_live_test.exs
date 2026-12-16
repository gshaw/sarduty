defmodule Web.ActivityCalendarLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.Activity
  alias App.Model.Team
  alias App.Repo

  @zone "America/Vancouver"

  setup %{conn: conn} do
    App.Clock.freeze(~U[2026-12-15 20:00:00Z])
    %{user: user, team: team} = user_with_team_fixture()
    %{conn: log_in_user(conn, user), team: team}
  end

  defp open(conn, team, query \\ %{}),
    do: live(conn, ~p"/teams/#{team}/activities/calendar?#{query}")

  defp on(team, title, started_at, finished_at, attrs \\ %{}) do
    times = %{title: title, started_at: utc(started_at), finished_at: utc(finished_at)}
    activity_fixture(team, Map.merge(times, attrs))
  end

  defp utc(naive),
    do: naive |> DateTime.from_naive!(@zone) |> DateTime.shift_zone!("Etc/UTC")

  defp retitle!(activity, title),
    do: activity |> Ecto.Changeset.change(title: title) |> Repo.update!()

  defp count(lv, selector),
    do: lv |> render() |> LazyHTML.from_fragment() |> LazyHTML.query(selector) |> Enum.count()

  describe "the month" do
    test "is this one, with today marked, for a team admin, who has Add activity", ctx do
      {:ok, lv, _html} = open(ctx.conn, ctx.team)

      assert has_element?(lv, "h2", "December 2026")
      assert page_title(lv) =~ "December 2026"
      assert has_element?(lv, "#cal-2026-12-15.is-today")
      assert has_element?(lv, "#dots-2026-12-15.is-today")

      assert has_element?(
               lv,
               ~s{#activity-add.btn-primary[href="/teams/#{ctx.team.subdomain}/activities/new"]}
             )

      assert has_element?(
               lv,
               ~s{#activity-add + #activity-table.btn-secondary[href="/teams/#{ctx.team.subdomain}/activities"]},
               "Table"
             )
    end

    test "is this one for a member, with no Add activity", _ctx do
      %{user: user, team: team} = member_with_login_fixture()
      {:ok, lv, _html} = build_conn() |> log_in_user(user) |> open(team)

      assert has_element?(lv, "h2", "December 2026")
      refute has_element?(lv, "#activity-add")
      assert has_element?(lv, "#activity-table.btn-primary", "Table")
    end

    test "links to the months before and after, naming a year that differs", ctx do
      {:ok, lv, _html} = open(ctx.conn, ctx.team, %{month: "2026-12"})
      assert lv |> element("#month-before") |> render() =~ ~r/>November</
      assert has_element?(lv, "#month-after", "January 2027")
      assert has_element?(lv, "#month-before [aria-hidden]", "Nov")
      assert has_element?(lv, "#month-after [aria-hidden]", "Jan")

      lv |> element("#month-after") |> render_click()
      assert_patch(lv, ~p"/teams/#{ctx.team}/activities/calendar?month=2027-01")
      assert has_element?(lv, "h2", "January 2027")
      assert page_title(lv) =~ "January 2027"
      refute has_element?(lv, ".is-today")
      assert has_element?(lv, "#month-before", "December 2026")
      assert lv |> element("#month-after") |> render() =~ ~r/>February</
    end

    test "that isn't one is a 404", ctx do
      for month <- ["2026-13", "soon"] do
        assert_error_sent 404, fn ->
          get(ctx.conn, ~p"/teams/#{ctx.team}/activities/calendar?month=#{month}")
        end
      end
    end
  end

  test "a kind that isn't on it is a 404", ctx do
    assert_error_sent 404, fn ->
      get(ctx.conn, ~p"/teams/#{ctx.team}/activities/calendar?activity=chore")
    end
  end

  test "drafts are on it; chores, deleted activities, and other teams' aren't", ctx do
    on(ctx.team, "Rope practice", ~N[2026-12-08 19:00:00], ~N[2026-12-08 21:00:00])

    on(ctx.team, "Called off", ~N[2026-12-09 19:00:00], ~N[2026-12-09 21:00:00], %{
      deleted_at: ~U[2026-12-01 06:00:00Z]
    })

    on(team_fixture(), "Another team's", ~N[2026-12-10 19:00:00], ~N[2026-12-10 21:00:00])

    chore_activity_fixture(ctx.team, [60], %{
      started_at: utc(~N[2026-12-01 00:00:00]),
      finished_at: utc(~N[2026-12-01 00:00:00])
    })

    {:ok, lv, _html} = open(ctx.conn, ctx.team)

    assert has_element?(lv, "#cal-2026-12-08", "Rope practice")
    assert count(lv, "#calendar-grid .cal-act") == 1
    assert count(lv, "#days .cal-act") == 1
  end

  test "a tile counts the month's activities of its kind and shows only those", ctx do
    on(ctx.team, "Class", ~N[2026-12-08 09:00:00], ~N[2026-12-10 17:00:00])
    event = %{activity_kind: "event"}
    on(ctx.team, "Trail safety booth", ~N[2026-12-19 10:00:00], ~N[2026-12-19 14:00:00], event)
    # Overnight into December, so it's on November 30 only.
    on(ctx.team, "Night search", ~N[2026-11-30 20:00:00], ~N[2026-12-01 03:30:00])
    {:ok, lv, _html} = open(ctx.conn, ctx.team)

    assert has_element?(lv, "#calendar-tile-all[aria-current] .stat-switch-value", "2")
    assert has_element?(lv, "#calendar-tile-exercise .stat-switch-value", "1")
    assert has_element?(lv, "#calendar-tile-incident.is-zero")

    lv |> element("#calendar-tile-event") |> render_click()
    assert_patch(lv, ~p"/teams/#{ctx.team}/activities/calendar?month=2026-12&activity=event")
    assert count(lv, "#calendar-grid .cal-act") == 1
    assert has_element?(lv, "#cal-2026-12-19", "Trail safety booth")
    assert has_element?(lv, "#calendar-tile-all .stat-switch-value", "2")

    lv |> element("#month-after") |> render_click()
    assert has_element?(lv, "#calendar-tile-event[aria-current]")
    assert has_element?(lv, "#days-empty", "No events in January 2027.")
  end

  test "a long activity from last month is on this one from the 1st", ctx do
    long = on(ctx.team, "Class", ~N[2026-11-29 09:00:00], ~N[2026-12-02 17:00:00])
    {:ok, lv, _html} = open(ctx.conn, ctx.team)

    assert has_element?(lv, "#cal-2026-12-01-#{long.id}.is-later", "Class")
    refute has_element?(lv, "#cal-2026-12-01-#{long.id} .cal-time")
    assert has_element?(lv, "#day-2026-12-02-#{long.id}.is-later", "Class")
    assert count(lv, "#calendar-grid .cal-act") == 2
  end

  describe "on a phone" do
    test "a day has 4 dots at most, and the list only days with something on", ctx do
      for hour <- 10..15 do
        start = NaiveDateTime.new!(~D[2026-12-12], Time.new!(hour, 0, 0))
        on(ctx.team, "Session #{hour}", start, NaiveDateTime.add(start, 1, :hour))
      end

      on(ctx.team, "Rope practice", ~N[2026-12-08 19:00:00], ~N[2026-12-08 21:00:00])
      {:ok, lv, _html} = open(ctx.conn, ctx.team)

      assert count(lv, "#dots-2026-12-12 .dot.marker-exercise") == 4
      assert count(lv, "#day-2026-12-12 .cal-act") == 6
      assert count(lv, "#days > .days-row") == 2

      assert has_element?(
               lv,
               ~s{button#dots-2026-12-12[data-day="day-2026-12-12"][aria-label="Dec 12, 2026, 6 activities"]}
             )

      assert has_element?(lv, ~s{button#dots-2026-12-08[aria-label="Dec 8, 2026, 1 activity"]})
      assert count(lv, "#dots button") == 2
      refute has_element?(lv, "#days-empty")
    end

    test "a month with nothing on says so", ctx do
      {:ok, lv, _html} = open(ctx.conn, ctx.team)

      assert has_element?(lv, "#days-empty", "No activities in December 2026.")
      refute has_element?(lv, "#dots button")
    end
  end

  test "an activity is a link with its kind, and its title and times as the tip", ctx do
    night = on(ctx.team, "Navigation night", ~N[2026-12-15 19:00:00], ~N[2026-12-15 21:30:00])

    weekend =
      on(ctx.team, "Avalanche weekend", ~N[2026-12-05 09:00:00], ~N[2026-12-06 17:00:00])

    {:ok, lv, _html} = open(ctx.conn, ctx.team)

    for {activity, day, tip} <- [
          {night, "2026-12-15", "Navigation night · Dec 15, 2026, 19:00–21:30"},
          {weekend, "2026-12-05", "Avalanche weekend · Dec 5, 2026, 09:00 to Dec 6, 2026, 17:00"},
          {weekend, "2026-12-06", "Avalanche weekend · Dec 5, 2026, 09:00 to Dec 6, 2026, 17:00"}
        ],
        layout <- ["cal", "day"] do
      link = "##{layout}-#{day}-#{activity.id}"
      path = "/teams/#{ctx.team.subdomain}/activities/#{activity.id}"

      assert has_element?(lv, ~s{#{link}[href="#{path}"][title="#{tip}"] .sr-only}, "Exercise")
    end

    assert has_element?(lv, "#cal-2026-12-15-#{night.id} .cal-time", "19:00")
  end

  describe "a change elsewhere" do
    setup ctx do
      activity =
        on(ctx.team, "Rope practice", ~N[2027-01-12 19:00:00], ~N[2027-01-12 21:00:00])

      {:ok, lv, _html} = open(ctx.conn, ctx.team, %{month: "2027-01"})
      %{lv: lv, activity: activity}
    end

    test "shows on the month open, from SAR Duty and from the sync", %{lv: lv} = ctx do
      reloads(lv, fn ->
        retitle!(ctx.activity, "Rope practice, night")
        Activity.changed(ctx.activity)
      end)

      assert has_element?(lv, "#cal-2027-01-12", "Rope practice, night")

      reloads(lv, fn ->
        retitle!(ctx.activity, "Copied from D4H")
        Team.synced(ctx.team.id, ["incidents"])
      end)

      assert has_element?(lv, "#cal-2027-01-12", "Copied from D4H")
      assert has_element?(lv, "h2", "January 2027")
    end

    test "in a burst reloads once", %{lv: lv} = ctx do
      burst = fn -> for _reply <- 1..5, do: Activity.changed(ctx.activity) end
      assert reloads(lv, burst, 200) == 1
    end
  end
end
