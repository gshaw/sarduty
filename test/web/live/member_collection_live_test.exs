defmodule Web.MemberCollectionLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.ChangeSet
  alias App.Model.GroupMember
  alias App.Model.GroupMembershipChange
  alias App.Repo

  test "renders members collection", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()

    {:ok, _lv, html} =
      conn
      |> log_in_user(user)
      |> live(~p"/teams/#{team}/members")

    assert html =~ "Members"
  end

  # It needs member logins (#645). One You badge marks the reader everywhere (#1102).
  test "the person reading has a You badge beside their name", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    team = team |> Ecto.Changeset.change(member_logins: true) |> Repo.update!()
    me = Repo.get_by!(App.Model.Member, team_id: team.id, email: user.email)
    other = member_fixture(team, %{name: "Blake Ground"})

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/members")

    assert has_element?(lv, "#standing-#{me.id}-you.badge-primary", "You")
    refute has_element?(lv, "#standing-#{other.id}-you")
  end

  test "the Group filter lists the group's members only", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    rope = group_fixture(team, %{title: "Rope rescue"})
    in_rope = member_fixture(team, %{name: "Avery Rope"})
    member_fixture(team, %{name: "Blake Ground"})
    group_member_fixture(rope, in_rope)

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/members")

    lv |> form("#member-filters", values: %{group: rope.id}) |> render_change()

    assert has_element?(lv, "#member_collection", "Avery Rope")
    refute has_element?(lv, "#member_collection", "Blake Ground")
    assert has_element?(lv, ".filter-bar-chips a", "Rope rescue")

    # The combobox lists its empty option, All, so one pick clears the filter.
    assert has_element?(lv, "#values_group-combobox[data-clearable] option[value='']", "All")
    lv |> form("#member-filters", values: %{group: ""}) |> render_change()
    assert has_element?(lv, "#member_collection", "Blake Ground")
  end

  # Another team's group isn't on the menu, so the filter starts at All (#784): the list
  # is this team's members, and never the other team's.
  test "another team's group filters nothing and finds none of its members", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    other_team = team_fixture()
    other_group = group_fixture(other_team)
    group_member_fixture(other_group, member_fixture(other_team, %{name: "Other Member"}))
    member_fixture(team, %{name: "Our Member"})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members?group=#{other_group.id}")

    assert has_element?(lv, "#member_collection", "Our Member")
    refute has_element?(lv, "#member_collection", "Other Member")
  end

  test "lists members not at an activity in the team's time frame, with when they last were",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    joined = ~U[2025-01-01 00:00:00Z]
    old = activity_fixture(team, %{started_at: DateTime.add(DateTime.utc_now(), -200, :day)})
    recent = activity_fixture(team, %{started_at: DateTime.add(DateTime.utc_now(), -10, :day)})
    drifting = member_fixture(team, %{joined_at: joined})
    attendance_fixture(old, drifting)
    never = member_fixture(team, %{joined_at: joined})
    seen = member_fixture(team, %{joined_at: joined})
    attendance_fixture(recent, seen)

    {:ok, lv, _html} =
      conn
      |> log_in_user(user)
      |> live(~p"/teams/#{team}/members?attended=90")

    assert has_element?(lv, "#member-filters select[name='values[attended]']")
    assert has_element?(lv, "#last-attended-#{drifting.id}")
    refute has_element?(lv, "#last-attended-#{drifting.id}", "Never")
    assert has_element?(lv, "#last-attended-#{never.id}", "Never")
    refute has_element?(lv, "#last-attended-#{seen.id}")
    # The clock's reason shows only when it isn't the last activity.
    refute has_element?(lv, "#clock-starts-#{drifting.id}")
    assert has_element?(lv, "#clock-starts-#{never.id}", "Joined")
  end

  test "the Attended filter offers every time frame, even with the setting off",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    team |> Ecto.Changeset.change(not_seen_days: nil) |> App.Repo.update!()
    joined = ~U[2025-01-01 00:00:00Z]
    old = activity_fixture(team, %{started_at: DateTime.add(DateTime.utc_now(), -200, :day)})
    drifting = member_fixture(team, %{joined_at: joined})
    attendance_fixture(old, drifting)

    {:ok, lv, _html} =
      conn
      |> log_in_user(user)
      |> live(~p"/teams/#{team}/members?attended=180")

    for days <- ~w(30 60 90 180 365),
        do: assert(has_element?(lv, "select[name='values[attended]'] option[value='#{days}']"))

    assert has_element?(lv, "#last-attended-#{drifting.id}")

    {:ok, lv, _html} = live(conn |> log_in_user(user), ~p"/teams/#{team}/members?attended=365")
    refute has_element?(lv, "#last-attended-#{drifting.id}")
  end

  test "an empty Attended filter shows no clock, the same as All", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team)

    {:ok, lv, _html} = live(conn |> log_in_user(user), ~p"/teams/#{team}/members?attended=")

    assert has_element?(lv, "#last-attended-#{member.id}")
    refute has_element?(lv, "#attended-hint")
    refute has_element?(lv, "#clock-starts-#{member.id}")
  end

  test "Last attended shows without a filter and sorts with never attended first (#367)",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    old = activity_fixture(team, %{started_at: ~U[2026-01-10 18:00:00Z]})
    recent = activity_fixture(team, %{started_at: DateTime.add(DateTime.utc_now(), -3, :day)})

    deleted =
      activity_fixture(team, %{
        started_at: DateTime.add(DateTime.utc_now(), -1, :day),
        deleted_at: DateTime.utc_now() |> DateTime.truncate(:second)
      })

    drifting = member_fixture(team, %{name: "Aaron Drifting"})
    attendance_fixture(old, drifting)
    attendance_fixture(deleted, drifting)
    seen = member_fixture(team, %{name: "Bea Seen"})
    attendance_fixture(recent, seen)
    never = member_fixture(team, %{name: "Cy Never"})

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/members")

    assert has_element?(lv, ~s(#last-attended-#{drifting.id}[title="Jan 10, 2026"]))
    assert has_element?(lv, "#last-attended-#{never.id}", "Never")

    {:ok, _lv, html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members?sort=attended")

    assert names_in_order(html, [never.name, drifting.name, seen.name])

    {:ok, _lv, html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members?sort=attended-")

    assert names_in_order(html, [seen.name, drifting.name, never.name])
  end

  test "a sign-up for a coming activity isn't attended: no last attended, no count (#364)",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    now = DateTime.truncate(DateTime.utc_now(), :second)
    coming = activity_fixture(team, %{started_at: DateTime.add(now, 7, :day)})
    member = member_fixture(team, %{name: "Aaron Signed Up"})
    attendance_fixture(coming, member, %{started_at: coming.started_at})

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/members?when=all")

    assert has_element?(lv, "#last-attended-#{member.id}", "Never")
    refute has_element?(lv, "#member_collection tr", "1 hour")
  end

  test "a rolling Period counts activities in it and lists members on the team in it (#367)",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    now = DateTime.truncate(DateTime.utc_now(), :second)
    recent = activity_fixture(team, %{started_at: DateTime.add(now, -10, :day)})
    old = activity_fixture(team, %{started_at: DateTime.add(now, -120, :day)})
    joined = ~U[2024-01-01 00:00:00Z]

    busy = member_fixture(team, %{name: "Aaron Busy", joined_at: joined})
    attendance_fixture(recent, busy, %{started_at: recent.started_at})
    attendance_fixture(old, busy, %{started_at: old.started_at})
    quiet = member_fixture(team, %{name: "Bea Quiet", joined_at: joined})
    attendance_fixture(old, quiet, %{started_at: old.started_at})

    left_long_ago =
      member_fixture(team, %{
        name: "Cy Retired",
        joined_at: joined,
        left_at: DateTime.add(now, -200, :day)
      })

    {:ok, _lv, html} =
      conn
      |> log_in_user(user)
      |> live(~p"/teams/#{team}/members?when=90d&standing=all&sort=activities")

    assert html =~ busy.name
    assert html =~ quiet.name
    refute html =~ left_long_ago.name
    assert names_in_order(html, [quiet.name, busy.name])

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members?when=90d")

    assert has_element?(lv, "#member-filters select[name='values[when]'] option[value='90d']")
    assert has_element?(lv, "#member-filters .filter-menu.is-on", "Period")
  end

  test "an old year link still opens that year (#367)", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team, %{joined_at: ~U[2024-01-01 00:00:00Z]})
    activity = activity_fixture(team, %{started_at: ~U[2025-03-10 18:00:00Z]})
    attendance_fixture(activity, member, %{started_at: activity.started_at})

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/members?when=2025")

    assert has_element?(
             lv,
             "#member-filters select[name='values[when]'] option[selected][value='2025']"
           )
  end

  test "Standing: Not retired leaves out retired members; Retired and All show them",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    current = member_fixture(team, %{name: "Cara Current"})
    left = member_fixture(team, %{name: "Lee Left", left_at: ~U[2025-06-01 00:00:00Z]})
    retired = member_fixture(team, %{name: "Rae Retired", d4h_status: "RETIRED"})
    # Not a person, so the team has a current member who isn't active and shows Standing.
    leaving =
      member_fixture(team, %{
        not_a_person: true,
        left_at: DateTime.add(DateTime.utc_now(), 30, :day)
      })

    gone_bot = member_fixture(team, %{not_a_person: true, left_at: ~U[2025-06-01 00:00:00Z]})
    everyone = [current, left, retired, leaving, gone_bot]

    for {standing, shown} <- [
          {"current", [current, leaving]},
          {"retired", [left, retired, gone_bot]},
          {"not_a_person", [leaving]},
          {"all", everyone}
        ] do
      {:ok, lv, _html} =
        conn
        |> log_in_user(user)
        |> live(~p"/teams/#{team}/members?when=all&standing=#{standing}")

      for member <- everyone do
        assert has_element?(lv, "#last-attended-#{member.id}") == member in shown
      end

      assert has_element?(lv, "table th", "Retired") == standing in ["retired", "all"]
    end

    {:ok, lv, _html} = live(conn |> log_in_user(user), ~p"/teams/#{team}/members")
    assert has_element?(lv, "#member-tile-current[aria-current=page]", "Not retired")

    {:ok, lv, _html} =
      live(conn |> log_in_user(user), ~p"/teams/#{team}/members?when=all&standing=all")

    assert has_element?(lv, "#standing-#{left.id}", "Retired")
    assert has_element?(lv, "#standing-#{gone_bot.id}", "Retired")

    refute has_element?(lv, "#standing-#{current.id}")
    assert has_element?(lv, "#standing-#{leaving.id}", "Not a person")

    # The Retired tile says it for every row, so no badge repeats it.
    {:ok, lv, _html} =
      live(conn |> log_in_user(user), ~p"/teams/#{team}/members?when=all&standing=retired")

    assert has_element?(lv, "#last-attended-#{left.id}")
    refute has_element?(lv, "#standing-#{left.id}")
  end

  test "the Standing switch counts each standing and has no All (#469)", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member_fixture(team, %{name: "Cara Current"})
    member_fixture(team, %{name: "Nico Bot", not_a_person: true})
    member_fixture(team, %{name: "Rae Retired", left_at: ~U[2025-06-01 00:00:00Z]})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members?when=all&q=cara")

    # Each tile counts the search's matches in it (#935): Cara only.
    assert has_element?(lv, "#member-tile-current", "1")
    assert has_element?(lv, "#member-tile-active", "1")
    assert has_element?(lv, "#member-tile-not_a_person", "0")
    assert has_element?(lv, "#member-tile-retired", "0")
    refute has_element?(lv, "#member-tile-all")
    refute has_element?(lv, "select[name='values[standing]']")
    refute has_element?(lv, "#member-filters-summary strong")
  end

  test "a search that finds no one offers all members, and All shows as a menu (#469)",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member_fixture(team, %{name: "Rae Retired", left_at: ~U[2025-06-01 00:00:00Z]})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members?when=all&q=rae")

    lv |> element("#no-matching-members a", "Search all members") |> render_click()
    assert assert_patch(lv) =~ "standing=all"
    assert has_element?(lv, "td", "Rae Retired")
    refute has_element?(lv, "#member-switch [aria-current]")
    assert has_element?(lv, "select[name='values[standing]'] option[selected]", "All")
  end

  test "the Standing filter keeps active, away, or not a person members (#367)",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    today = Service.Period.today(DateTime.utc_now(), team.timezone)
    active = member_fixture(team, %{name: "Aaron Active"})
    away = member_fixture(team, %{name: "Bea Away"})
    away_period_fixture(away, Date.add(today, -3), Date.add(today, 30))
    back = member_fixture(team, %{name: "Cy Back"})
    away_period_fixture(back, Date.add(today, -60), Date.add(today, -1))
    bot = member_fixture(team, %{name: "Door Bot", not_a_person: true})

    other_team = team_fixture()
    other_away = member_fixture(other_team)
    away_period_fixture(other_away, Date.add(today, -3), Date.add(today, 30))

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/members")

    # The Member column's badge: none for active.
    refute has_element?(lv, "#standing-#{active.id}")
    refute has_element?(lv, "#standing-#{back.id}")
    assert has_element?(lv, "#standing-#{bot.id}", "Not a person")
    until = today |> Date.add(30) |> Service.Format.date_short()
    assert has_element?(lv, "#standing-#{away.id}", "Away until #{until}")

    for {standing, shown} <- [
          {"active", [active, back]},
          {"away", [away]},
          {"not_a_person", [bot]}
        ] do
      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/teams/#{team}/members?standing=#{standing}")

      for member <- [active, away, back, bot] do
        assert has_element?(lv, "#last-attended-#{member.id}") == member in shown
      end
    end

    # The Away tile keeps the badge: each row's last day differs.
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/members?standing=away")
    assert has_element?(lv, "#standing-#{away.id}", "Away until #{until}")
  end

  test "the Standing filter takes several standings from the attendance check (#366)",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    today = Service.Period.today(DateTime.utc_now(), team.timezone)
    active = member_fixture(team)
    away = member_fixture(team)
    away_period_fixture(away, Date.add(today, -3), Date.add(today, 30))
    bot = member_fixture(team, %{not_a_person: true})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members?standing=active,away")

    assert has_element?(lv, "select[name='values[standing]'] option[selected]", "Active or away")
    assert has_element?(lv, "#last-attended-#{active.id}")
    assert has_element?(lv, "#last-attended-#{away.id}")
    refute has_element?(lv, "#last-attended-#{bot.id}")

    # A standing that isn't one starts the switch where it starts (#784).
    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members?standing=active,gone")

    assert has_element?(lv, "#member-tile-current[aria-current]")
  end

  # Tag, Details, Items, and Access are built-in reports now (#784 feedback), so what's
  # left fits on one row with no More filters.
  test "Period, Group, and Attended, with no More filters", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/members")

    refute has_element?(lv, "#member-filters-more")
    refute has_element?(lv, ".filter-menu.is-more")

    for name <- ~w(when group attended),
        do: assert(has_element?(lv, "#member-filters [name='values[#{name}]']"), name)

    for name <- ~w(activity_tag details items access),
        do: refute(has_element?(lv, "#member-filters [name='values[#{name}]']"), name)
  end

  test "Save as report opens New report on Members' text, named for the picks (#784)",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member_fixture(team, %{name: "Avery Chen"})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members?standing=active,away")

    assert lv |> element("#member-save-report") |> render() =~ "list=members"

    {:ok, lv, _html} =
      conn
      |> log_in_user(user)
      |> live(~p"/teams/#{team}/reports/new?list=members&standing=active,away&when=all")

    assert has_element?(lv, ~s|#report_name[value="Members: Active or away"]|)
    assert lv |> element("#report_query") |> render() =~ "switch standing"
    assert has_element?(lv, "#report-preview", "Avery Chen")

    # Not retired is where the list starts, so the name leaves it out.
    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/reports/new?list=members")

    assert has_element?(lv, ~s|#report_name[value="Members"]|)
  end

  defp names_in_order(html, names) do
    positions = Enum.map(names, &elem(:binary.match(html, &1), 0))
    positions == Enum.sort(positions)
  end

  # Away periods are often leave, and check-ins and missing details are team admins' own
  # lists: a member's list never filters, counts, sorts, or labels by them (#440). A
  # member reads Away as Active, so they get the Active tile: its count is everyone not
  # retired, retiring, or not a person, and can't say who is away (#784).
  describe "for a member" do
    setup %{conn: conn} do
      %{team: team, user: user, member: member} = member_with_login_fixture()
      today = Date.utc_today()
      away = member_fixture(team, %{name: "Avery Away", phone: nil})
      away_period_fixture(away, Date.add(today, -5), Date.add(today, 30))
      bot = member_fixture(team, %{name: "Nico Bot", not_a_person: true})
      member_fixture(team, %{name: "Rae Retired", left_at: ~U[2025-06-01 00:00:00Z]})
      %{conn: log_in_user(conn, user), team: team, member: member, away: away, bot: bot}
    end

    test "the roster with Not retired, Active, Not a person, and Retired, and no team admin filters",
         %{conn: conn, team: team, away: away, bot: bot} do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members?when=all")

      assert has_element?(lv, "td", "Avery Away")
      assert has_element?(lv, "td", "Nico Bot")
      assert has_element?(lv, "#member-tile-current", "3")
      assert has_element?(lv, "#member-tile-retired", "1")
      assert has_element?(lv, "#member-tile-active", "2")
      refute has_element?(lv, "#member-tile-away")
      assert has_element?(lv, "#member-tile-not_a_person", "1")
      refute has_element?(lv, "select[name='values[details]']")
      refute has_element?(lv, "select[name='values[attended]']")
      refute has_element?(lv, "#member-add")
      refute render(lv) =~ "Away until"

      # Away reads Active to a member: it's often leave.
      assert has_element?(lv, "#standing-#{bot.id}", "Not a person")
      refute has_element?(lv, "#standing-#{away.id}")
      refute has_element?(lv, ~s{th a[href*="sort=standing"]})
    end

    test "ignores the URL's Away, Attended, and Details",
         %{conn: conn, team: team} do
      for params <- [
            "standing=away",
            "standing=active,away",
            "attended=30",
            "details=missing"
          ] do
        {:ok, lv, _html} = live(conn, "/teams/#{team.subdomain}/members?when=all&#{params}")

        assert has_element?(lv, "#member-tile-current[aria-current]"), params
        assert has_element?(lv, "td", "Avery Away"), params
        assert has_element?(lv, "td", "Nico Bot"), params
        refute has_element?(lv, "#attended-hint"), params
        refute has_element?(lv, "th", "Missing"), params
      end
    end

    test "Active lists members who are away, with no badge", %{conn: conn, team: team, away: away} do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members?when=all&standing=active")

      assert has_element?(lv, "#member-tile-active[aria-current]")
      assert has_element?(lv, "td", away.name)
      refute has_element?(lv, "#standing-#{away.id}")
      refute has_element?(lv, "td", "Nico Bot")
    end

    test "Not a person filters to bot accounts", %{conn: conn, team: team, away: away} do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members?when=all&standing=not_a_person")

      assert has_element?(lv, "#member-tile-not_a_person[aria-current]")
      assert has_element?(lv, "td", "Nico Bot")
      refute has_element?(lv, "td", away.name)
    end

    test "All shows retired members, with the Standing menu", %{conn: conn, team: team} do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members?when=all&standing=all")

      assert has_element?(lv, "td", "Rae Retired")
      assert has_element?(lv, "th", "Retired")

      for {value, shown?} <- [current: true, retired: true, all: true, active: true, away: false] do
        assert has_element?(lv, "select[name='values[standing]'] option[value=#{value}]") ==
                 shown?
      end
    end
  end

  describe "adding and removing many members from a group (#547)" do
    setup %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture()
      team = team |> Ecto.Changeset.change(d4h_access_key: "key") |> Repo.update!()
      trainees = group_fixture(team, %{title: "Trainees"})
      avery = member_fixture(team, %{name: "Avery Chen", d4h_member_id: 501})
      quinn = member_fixture(team, %{name: "Quinn Laval", d4h_member_id: 502})
      robin = member_fixture(team, %{name: "Robin Tse", d4h_member_id: 503})
      stub_d4h()

      %{
        conn: log_in_user(conn, user),
        team: team,
        user: user,
        trainees: trainees,
        avery: avery,
        quinn: quinn,
        robin: robin
      }
    end

    test "ticks members, adds them, and skips the one in the group already", ctx do
      group_member_fixture(ctx.trainees, ctx.robin)
      {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members")

      assert has_element?(lv, "#member_collection-select-all")
      ids = [ctx.avery.id, ctx.quinn.id, ctx.robin.id]

      # Nothing picked, and no Group box until a choice is.
      check(lv, ids)
      refute has_element?(lv, "#member-change input[type=radio][checked]")
      refute has_element?(lv, "#member-group-id")
      assert has_element?(lv, "#member-change-send[disabled]", "Change members")
      assert has_element?(lv, "#member-bar-hint", "Select what to do.")

      check(lv, ids, "add")
      assert has_element?(lv, "#member-group-id-select option", "Trainees")
      assert has_element?(lv, "#member-change-send[disabled]", "Add to group")
      assert has_element?(lv, "#member-bar-hint", "Select a group.")

      pick(lv, ids, "add", ctx.trainees.id)

      assert has_element?(
               lv,
               "#member-change",
               "Adds 2 of the 3 checked to Trainees. Robin Tse is in it already."
             )

      assert has_element?(
               lv,
               "#member-change",
               "Takes 1 of the 3 checked out of Trainees. Avery Chen and Quinn Laval aren't in it."
             )

      assert has_element?(lv, "#member-change-send", "Add 2 to group")
      refute has_element?(lv, "#member-change-send[data-confirm]")
      submit(lv, ids, "add", ctx.trainees.id)

      assert_received {:d4h, "POST", "/member-group-memberships", %{"memberId" => 501}}
      assert_received {:d4h, "POST", "/member-group-memberships", %{"memberId" => 502}}
      refute_received {:d4h, "POST", _path, %{"memberId" => 503}}
      refute_received {:d4h, "GET", _path, _body}

      assert has_element?(
               lv,
               "#flash-info",
               "2 members added to Trainees. 1 was in Trainees already."
             )

      refute has_element?(lv, "#member_collection tbody input[checked]")

      in_group = GroupMember.member_ids(ctx.team.id, ctx.trainees.id)
      assert in_group == MapSet.new(ids)

      # One set, with the group on it, so History names it.
      assert [change_set] = Repo.all(ChangeSet)
      assert %{source: :edit, group_id: group_id} = change_set
      assert group_id == ctx.trainees.id

      changes = GroupMembershipChange.recent_for_group(ctx.trainees)
      assert length(changes) == 2
      assert Enum.all?(changes, &(&1.action == :add and &1.user_id == ctx.user.id))
    end

    test "removes ticked members after a confirm naming them", ctx do
      avery_in = group_member_fixture(ctx.trainees, ctx.avery)
      quinn_in = group_member_fixture(ctx.trainees, ctx.quinn)
      {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members")

      ids = [ctx.avery.id, ctx.quinn.id, ctx.robin.id]
      pick(lv, ids, "remove", ctx.trainees.id)

      # The confirm names only who it removes: Robin isn't in Trainees.
      assert has_element?(
               lv,
               ~s(#member-change-send[data-confirm="Remove Avery Chen and Quinn Laval from Trainees?"]),
               "Remove 2 from group"
             )

      # Nobody checked is in it: the choice stays picked, and the button says why.
      pick(lv, [ctx.robin.id], "remove", ctx.trainees.id)
      assert has_element?(lv, "#member-change-choice_remove[checked]")
      assert has_element?(lv, "#member-change-send[disabled]", "Remove from group")
      assert has_element?(lv, "#member-bar-hint", "Nobody checked is in Trainees.")

      submit(lv, ids, "remove", ctx.trainees.id)

      for group_member <- [avery_in, quinn_in] do
        path = "/member-group-memberships/#{group_member.d4h_group_membership_id}"
        assert_received {:d4h, "DELETE", ^path, nil}
      end

      assert has_element?(
               lv,
               "#flash-info",
               "2 members removed from Trainees. 1 was not in Trainees."
             )

      assert GroupMember.member_ids(ctx.team.id, ctx.trainees.id) == MapSet.new()
    end

    test "Retiring has its own words, and asks both ways", ctx do
      retiring = group_fixture(ctx.team, %{title: "Leaving"})

      ctx.team
      |> Ecto.Changeset.change(retiring_d4h_group_id: retiring.d4h_group_id)
      |> Repo.update!()

      group_member_fixture(retiring, ctx.quinn)
      {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members")

      pick(lv, [ctx.avery.id], "add", retiring.id)

      assert has_element?(
               lv,
               "#member-change",
               "Marks the 1 checked as retiring. They can't log in to SAR Duty from now on."
             )

      assert has_element?(
               lv,
               ~s(#member-change-send[data-confirm^="Mark Avery Chen as retiring? They can't log in"]),
               "Mark 1 as retiring"
             )

      # Quinn is retiring, so under Retired.
      {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members?standing=retired")
      pick(lv, [ctx.quinn.id], "remove", retiring.id)

      assert has_element?(
               lv,
               ~s(#member-change-send[data-confirm^="Mark Quinn Laval as not retiring?"]),
               "Mark 1 as not retiring"
             )
    end

    test "names each member the service refuses, and adds the rest", ctx do
      refused = member_fixture(ctx.team, %{name: "Sky Refused", d4h_member_id: 666})
      {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members")

      submit(lv, [ctx.avery.id, refused.id], "add", ctx.trainees.id)

      assert has_element?(lv, "#flash-info", "1 member added to Trainees.")
      assert has_element?(lv, "#group-not-changed", "1 member not added to Trainees")
      assert has_element?(lv, "#not-changed-#{refused.id}", "Sky Refused")
      assert GroupMember.member_ids(ctx.team.id, ctx.trainees.id) == MapSet.new([ctx.avery.id])

      assert [%{error: error}] =
               ctx.trainees |> GroupMembershipChange.recent_for_group() |> Enum.filter(& &1.error)

      assert error =~ "D4H"
    end

    test "asks for a group and for members", ctx do
      {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members")

      submit(lv, [ctx.avery.id], "add", "")
      assert has_element?(lv, "#flash-error", "Select a group.")

      submit(lv, [], "add", ctx.trainees.id)
      assert has_element?(lv, "#flash-error", "Select members.")

      render_submit(lv, "set-group", %{"member_ids" => ["#{ctx.avery.id}"]})
      assert has_element?(lv, "#flash-error", "Select what to do.")
      refute_received {:d4h, _method, _path, _body}
    end

    test "a group with rules is not listed, and refused when its id is sent", ctx do
      callout = group_fixture(ctx.team, %{title: "Callout"})
      group_rule_fixture(callout, ctx.trainees)
      {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members")

      check(lv, [ctx.avery.id], "add")
      assert has_element?(lv, "#member-group-id-select option", "Trainees")
      refute has_element?(lv, "#member-group-id-select option", "Callout")

      send_set_group(lv, callout.id, [ctx.avery.id])

      assert has_element?(lv, "#flash-error", "Callout has rules, which decide who is in it.")
      refute_received {:d4h, _method, _path, _body}
    end

    test "another team's group and members are refused", ctx do
      other = team_fixture()
      other_group = group_fixture(other)
      stranger = member_fixture(other)
      {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members")

      send_set_group(lv, other_group.id, [ctx.avery.id])
      assert has_element?(lv, "#flash-error", "Select a group.")

      send_set_group(lv, ctx.trainees.id, [stranger.id])
      assert has_element?(lv, "#flash-error", "Select members.")
      refute_received {:d4h, _method, _path, _body}
    end

    test "a member gets no boxes or buttons, and their events are refused" do
      %{team: team, user: user} = member_with_login_fixture()
      group = group_fixture(team, %{title: "Trainees"})
      avery = member_fixture(team, %{name: "Avery Chen"})
      {:ok, lv, _html} = build_conn() |> log_in_user(user) |> live(~p"/teams/#{team}/members")

      assert has_element?(lv, "#member_collection", "Avery Chen")
      refute has_element?(lv, "#member-group-form")
      refute has_element?(lv, "#member_collection-select-all")

      send_set_group(lv, group.id, [avery.id])

      refute_received {:d4h, _method, _path, _body}
      assert GroupMember.member_ids(team.id, group.id) == MapSet.new()
    end
  end

  # Ask for a photo (#1030) is a choice for the checked members, on a team with Member
  # photos on: the Photo filter finds who has none, and the bar's button asks them.
  describe "asking the checked members for a photo (#1030)" do
    import Swoosh.TestAssertions

    alias App.Model.PhotoAsk
    alias App.Operation.AskForPhoto

    setup %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture(%{team: %{member_photos_enabled: true}})
      avery = member_fixture(team, %{name: "Avery Chen", has_photo: false})
      quinn = member_fixture(team, %{name: "Quinn Laval", has_photo: false})
      robin = member_fixture(team, %{name: "Robin Tse", has_photo: false, email: nil})
      sam = member_fixture(team, %{name: "Sam Rivera", has_photo: true})

      %{
        conn: log_in_user(conn, user),
        team: team,
        user: user,
        avery: avery,
        quinn: quinn,
        robin: robin,
        sam: sam
      }
    end

    test "the Photo filter lists who has no photo, and who has one waiting", ctx do
      member_photo_fixture(ctx.quinn)
      {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members?photo=none")

      assert has_element?(lv, "#member_collection", "Avery Chen")
      assert has_element?(lv, "#member_collection", "Robin Tse")
      # Quinn added one that waits, so is not asked for another.
      refute has_element?(lv, "#member_collection", "Quinn Laval")
      refute has_element?(lv, "#member_collection", "Sam Rivera")
      assert has_element?(lv, ".filter-bar-chips a", "No photo")

      {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members?photo=waiting")
      assert has_element?(lv, "#member_collection", "Quinn Laval")
      refute has_element?(lv, "#member_collection", "Avery Chen")
    end

    test "under Waiting a member opens their ID card tab, where the photo is checked", ctx do
      member_photo_fixture(ctx.quinn)
      page = "/teams/#{ctx.team.subdomain}/members/#{ctx.quinn.id}"

      {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members?photo=waiting")
      assert has_element?(lv, ~s|#member_collection a[href="#{page}/card"]|, "Quinn Laval")

      {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members")
      assert has_element?(lv, ~s|#member_collection a[href="#{page}"]|, "Quinn Laval")
    end

    test "with no groups kept by hand, Ask for a photo is the one choice", ctx do
      {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members")

      assert has_element?(lv, "#member_collection-select-all")
      assert has_element?(lv, "#member-change input[type=radio][value=ask]")
      refute has_element?(lv, "#member-change input[type=radio][value=add]")
      refute has_element?(lv, "#member-change input[type=radio][value=remove]")

      assert has_element?(
               lv,
               "#member-change",
               "Emails each of the checked a link to add their photo, with no login."
             )
    end

    test "asks who can be asked, in a confirm, and says who it skips", ctx do
      group_fixture(ctx.team, %{title: "Trainees"})
      {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members")
      ids = [ctx.avery.id, ctx.quinn.id, ctx.robin.id]

      # Beside the groups' two choices, and with no Group box.
      check(lv, ids, "ask")
      assert has_element?(lv, "#member-change input[type=radio][value=add]")
      assert has_element?(lv, "#member-change input[type=radio][value=ask][checked]")
      refute has_element?(lv, "#member-group-id")

      assert has_element?(
               lv,
               "#member-change",
               "Emails 2 of the 3 checked a link to add their photo, with no login. Robin Tse has no email, so cannot be asked."
             )

      assert has_element?(
               lv,
               ~s|#member-change-send[data-confirm="Ask Avery Chen and Quinn Laval for a photo? Each gets an email with a link to add one. No login needed."]|,
               "Ask 2 members"
             )

      refute has_element?(lv, "#member-change-send[data-confirm-check]")

      lv |> form("#member-group-form", %{member_ids: ids, change: "ask"}) |> render_submit()

      assert has_element?(lv, "#flash-info", "Asked 2 members for a photo.")
      asked = PhotoAsk |> Repo.all() |> Enum.map(& &1.member_id) |> Enum.sort()
      assert asked == Enum.sort([ctx.avery.id, ctx.quinn.id])
      assert_email_sent(subject: "#{ctx.team.name} needs a photo for your ID card")
      assert_email_sent(subject: "#{ctx.team.name} needs a photo for your ID card")

      # Nothing is checked after, and asking one of them again is an exception.
      refute has_element?(lv, "#member-change input[type=radio][checked]")
      check(lv, [ctx.avery.id], "ask")

      assert has_element?(
               lv,
               ~s|#member-change-send[data-confirm-check="I know members asked in the last 7 days should not be asked again. I'm making an exception."]|,
               "Ask 1 member"
             )
    end

    test "one asked by someone else since the page opened: nobody is asked, and the confirm now waits",
         ctx do
      {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members")
      ids = [ctx.avery.id, ctx.quinn.id]
      check(lv, ids, "ask")
      refute has_element?(lv, "#member-change-send[data-confirm-check]")

      other = App.AccountsFixtures.user_fixture()
      now = DateTime.utc_now()
      {:ok, [_ask]} = AskForPhoto.call(ctx.team, other, [ctx.quinn.id], [], now)
      assert_email_sent()

      lv |> form("#member-group-form", %{member_ids: ids, change: "ask"}) |> render_submit()

      assert has_element?(
               lv,
               "#flash-error",
               "Quinn Laval was asked since this page opened, so nobody was asked. Ask again to make an exception."
             )

      assert_no_email_sent()
      assert [%PhotoAsk{}] = Repo.all(PhotoAsk)

      # The checks stay, and the confirm now names Quinn and waits on its box.
      assert has_element?(lv, "#member-change-send[data-confirm-check]", "Ask 2 members")

      assert has_element?(
               lv,
               ~s|#member-change-send[data-confirm-warning^="Quinn Laval was asked"]|
             )

      lv |> form("#member-group-form", %{member_ids: ids, change: "ask"}) |> render_submit()
      assert has_element?(lv, "#flash-info", "Asked 2 members for a photo.")
    end

    test "with nobody checked who can be asked, the button waits and says why", ctx do
      {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members")

      check(lv, [ctx.robin.id], "ask")
      assert has_element?(lv, "#member-change-send[disabled]", "Ask for a photo")
      assert has_element?(lv, "#member-bar-hint", "Robin Tse has no email, so cannot be asked.")

      # The event as a browser could send it asks nobody.
      render_submit(lv, "set-group", %{"change" => "ask", "member_ids" => ["#{ctx.robin.id}"]})
      assert has_element?(lv, "#flash-error", "Nobody checked can be asked.")
      assert Repo.all(PhotoAsk) == []
    end

    test "with Member photos off there is no choice, and the event asks nobody", ctx do
      ctx.team |> Ecto.Changeset.change(member_photos_enabled: false) |> Repo.update!()
      {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members")

      refute has_element?(lv, "#member-group-form")
      render_submit(lv, "set-group", %{"change" => "ask", "member_ids" => ["#{ctx.avery.id}"]})
      assert Repo.all(PhotoAsk) == []
    end

    test "a member gets no choice, and their event is refused" do
      %{team: team, user: user} = member_with_login_fixture()
      team |> Ecto.Changeset.change(member_photos_enabled: true) |> Repo.update!()
      avery = member_fixture(team, %{name: "Avery Chen", has_photo: false})
      {:ok, lv, _html} = build_conn() |> log_in_user(user) |> live(~p"/teams/#{team}/members")

      refute has_element?(lv, "#member-group-form")
      refute has_element?(lv, "#values_photo")
      render_submit(lv, "set-group", %{"change" => "ask", "member_ids" => ["#{avery.id}"]})
      assert Repo.all(PhotoAsk) == []
    end
  end

  defp check(lv, member_ids, change \\ nil) do
    params = %{member_ids: member_ids}
    params = if change, do: Map.put(params, :change, change), else: params
    lv |> form("#member-group-form", params) |> render_change()
  end

  # A choice, then a group in the box that shows beside it.
  defp pick(lv, member_ids, change, group_id) do
    check(lv, member_ids, change)

    lv
    |> form("#member-group-form", %{member_ids: member_ids, change: change, group_id: group_id})
    |> render_change()
  end

  defp submit(lv, member_ids, change, group_id) do
    pick(lv, member_ids, change, group_id)

    lv
    |> form("#member-group-form", %{member_ids: member_ids, change: change, group_id: group_id})
    |> render_submit()
  end

  # The event as a browser could send it, with ids the form doesn't offer.
  defp send_set_group(lv, group_id, member_ids) do
    render_submit(lv, "set-group", %{
      "change" => "add",
      "group_id" => "#{group_id}",
      "member_ids" => Enum.map(member_ids, &"#{&1}")
    })
  end

  # D4H's answer to each write, sent to the test. Member 666 is refused.
  defp stub_d4h do
    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      path = String.replace(conn.request_path, ~r{^/v3/team/\d+}, "")
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      body = if body != "", do: Jason.decode!(body)
      send(test, {:d4h, conn.method, path, body})

      case {conn.method, body} do
        {"POST", %{"memberId" => 666}} ->
          conn |> Plug.Conn.put_status(400) |> Req.Test.json(%{"title" => "Bad Request"})

        {"POST", _body} ->
          id = System.unique_integer([:positive])
          Req.Test.json(conn, %{"id" => id, "member" => %{"id" => 1}, "group" => %{"id" => 1}})

        _other ->
          Req.Test.json(conn, %{})
      end
    end)
  end

  test "Retiring: under Retired, with a filter and a standing, only with a Retiring group (#514)",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    leavers = group_fixture(team, %{title: "Leavers"})
    today = Service.Period.today(DateTime.utc_now(), team.timezone)
    retiring = member_fixture(team, %{name: "Avery Retiring"})
    group_member_fixture(leavers, retiring)
    # Retiring wins over an away period.
    away_period_fixture(retiring, Date.add(today, -3), Date.add(today, 30))
    active = member_fixture(team, %{name: "Aaron Active"})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members?standing=all")

    refute has_element?(lv, ~s(option[value="retiring"]))

    team
    |> Ecto.Changeset.change(retiring_d4h_group_id: leavers.d4h_group_id)
    |> App.Repo.update!()

    # No Retiring tile: they no longer count as members, so they're under Retired.
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/members")
    refute has_element?(lv, "#member-tile-retiring")
    # Aaron and the team admin logged in; Avery is the 1 under Retired.
    assert has_element?(lv, "#member-tile-current", "2")
    assert has_element?(lv, "#member-tile-retired", "1")
    assert has_element?(lv, "#last-attended-#{active.id}")
    refute has_element?(lv, "#last-attended-#{retiring.id}")

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members?standing=retired")

    assert has_element?(lv, "#standing-#{retiring.id}", "Retiring")
    refute has_element?(lv, "#last-attended-#{active.id}")

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members?standing=retiring")

    assert has_element?(lv, ~s(option[value="retiring"][selected]))
    assert has_element?(lv, "#last-attended-#{retiring.id}")
    refute has_element?(lv, "#last-attended-#{active.id}")

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members?standing=away")

    refute has_element?(lv, "#last-attended-#{retiring.id}")
  end
end
