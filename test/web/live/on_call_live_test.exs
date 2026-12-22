defmodule Web.OnCallLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Repo

  # A team with the page on and three members: Alex Chen, a team admin; Avery Kowal, off
  # call; and Sam Rivera, who logs in as a member. The team's clock is Vancouver's.
  setup do
    %{team: team, member: sam, user: sam_user} = member_with_login_fixture(%{name: "Sam Rivera"})

    team =
      team
      |> Ecto.Changeset.change(
        on_call_enabled: true,
        d4h_on_call: true,
        timezone: "America/Vancouver"
      )
      |> Repo.update!()

    admin_user = App.AccountsFixtures.user_fixture()
    alex = manager_fixture(team, %{email: admin_user.email, name: "Alex Chen"})
    avery = member_fixture(team, %{name: "Avery Kowal", position: "Search manager"})

    %{
      team: team,
      sam: sam,
      alex: alex,
      avery: avery,
      sam_user: sam_user,
      admin_user: admin_user,
      member: log_in_user(build_conn(), sam_user),
      admin: log_in_user(build_conn(), admin_user)
    }
  end

  defp in_hours(hours), do: :second |> DateTime.utc_now() |> DateTime.add(hours, :hour)

  defp off(member, from, to, attrs \\ %{}),
    do:
      off_call_time_fixture(
        member,
        Map.merge(%{starts_at: in_hours(from), ends_at: in_hours(to)}, attrs)
      )

  defp today(team), do: Service.Period.today(DateTime.utc_now(), team.timezone)

  defp open(conn, team, params \\ []) do
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/on-call?#{params}")
    lv
  end

  defp current(lv),
    do: lv |> element("#on-call-switch a[aria-current=page]") |> render() |> text()

  defp tile(lv, view), do: lv |> element("#on-call-view-#{view}") |> render() |> text()

  defp names(lv) do
    lv
    |> render()
    |> Floki.parse_fragment!()
    |> Floki.find("#on-call-members td[data-label=Member] a")
    |> Enum.map(&Floki.text/1)
  end

  defp text(html),
    do:
      html |> Floki.parse_fragment!() |> Floki.text(sep: " ") |> String.split() |> Enum.join(" ")

  defp view_as(conn, team, member),
    do: conn |> post(~p"/teams/#{team}/members/#{member}/view-as") |> recycle()

  describe "who gets the page" do
    test "is not found while it is off, off in D4H, or D4H has not answered yet", ctx do
      for change <- [[on_call_enabled: false], [d4h_on_call: false], [d4h_on_call: nil]] do
        ctx.team |> Ecto.Changeset.change(change) |> Repo.update!()

        for conn <- [ctx.member, ctx.admin],
            do: assert_raise(Web.Status.NotFound, fn -> open(conn, ctx.team) end)

        ctx.team.id
        |> then(&Repo.get!(App.Model.Team, &1))
        |> Ecto.Changeset.change(on_call_enabled: true, d4h_on_call: true)
        |> Repo.update!()
      end

      assert open(ctx.member, ctx.team)
    end

    test "is not found on a SAR Duty Records team, which D4H never answers for" do
      %{user: user, team: team} = records_team_with_user_fixture()
      team |> Ecto.Changeset.change(on_call_enabled: true) |> Repo.update!()
      conn = log_in_user(build_conn(), user)
      assert_raise Web.Status.NotFound, fn -> open(conn, team) end
    end

    test "needs no member logins", ctx do
      ctx.team |> Ecto.Changeset.change(member_logins: false) |> Repo.update!()
      assert ctx.admin |> open(ctx.team) |> has_element?("#side-nav-on-call[aria-current=page]")
    end

    test "an unknown view is not found", ctx do
      assert_raise Web.Status.NotFound, fn -> open(ctx.admin, ctx.team, view: "late") end
    end
  end

  describe "the tiles" do
    test "a team admin opens on On call, and a member on Yours", ctx do
      off(ctx.avery, -1, 5)

      lv = open(ctx.admin, ctx.team)
      assert current(lv) == "2 On call"
      assert tile(lv, "off") == "1 Off call"
      assert tile(lv, "yours") == "0 Yours"
      assert names(lv) == ["Alex Chen", "Sam Rivera"]
      assert has_element?(lv, "#on-call-member-#{ctx.alex.id}-badge-you", "You")

      assert has_element?(
               lv,
               "#on-call-lead",
               "Members are on call unless they add off call time."
             )

      lv |> element("#on-call-view-off") |> render_click()
      assert_patch(lv, ~p"/teams/#{ctx.team}/on-call?view=off")
      assert names(lv) == ["Avery Kowal"]

      lv = open(ctx.member, ctx.team)
      assert current(lv) == "0 Yours"
      lv |> element("#on-call-view-on") |> render_click()
      assert_patch(lv, ~p"/teams/#{ctx.team}/on-call?view=on")
      assert names(lv) == ["Alex Chen", "Sam Rivera"]
    end

    test "retired, retiring, and not a person members are on no list and in no count", ctx do
      retiring = group_fixture(ctx.team, %{title: "Retiring"})

      ctx.team
      |> Ecto.Changeset.change(retiring_d4h_group_id: retiring.d4h_group_id)
      |> Repo.update!()

      group_member_fixture(retiring, member_fixture(ctx.team, %{name: "Riley Retiring"}))
      member_fixture(ctx.team, %{name: "Truck Bot", not_a_person: true})
      member_fixture(ctx.team, %{name: "Rae Retired", left_at: in_hours(-48)})

      off(member_fixture(ctx.team, %{name: "Ray Retired", d4h_status: "RETIRED"}), -1, 5)

      lv = open(ctx.admin, ctx.team)
      assert current(lv) == "3 On call"
      assert tile(lv, "off") == "0 Off call"
      assert names(lv) == ["Alex Chen", "Avery Kowal", "Sam Rivera"]

      lv = open(ctx.admin, ctx.team, view: "off")
      assert names(lv) == []
      assert has_element?(lv, "#nobody-off-call", "No members are off call")
    end

    test "a reader the team doesn't count gets no Yours", ctx do
      ctx.sam |> Ecto.Changeset.change(not_a_person: true) |> Repo.update!()

      lv = open(ctx.member, ctx.team)
      assert current(lv) == "2 On call"
      refute has_element?(lv, "#on-call-view-yours")
    end
  end

  describe "what each reader sees" do
    setup ctx do
      off(ctx.avery, -1, 30, %{note: "Skiing with family"})
      night = off(ctx.alex, 48, 60, %{note: "Night shift"})
      today = today(ctx.team)

      dana = member_fixture(ctx.team, %{name: "Dana Lee", position: "Ground searcher"})
      away_period_fixture(dana, Date.add(today, -3), Date.add(today, 20), %{reason: "Surgery"})
      # Two more on call, so the count line shows.
      for name <- ["Noor Aziz", "Priya Nair", "Quinn Laval", "Riley Okafor"],
          do: member_fixture(ctx.team, %{name: name})

      %{dana: dana, night: night, back: Date.add(today, 20)}
    end

    test "a team admin gets Until, the note, and who is away", ctx do
      lv = open(ctx.admin, ctx.team)
      assert has_element?(lv, "#on-call-count", "6 members")

      starts_at = ctx.night.starts_at
      until = Service.Format.datetime_coming_up(starts_at, DateTime.utc_now(), ctx.team.timezone)
      assert lv |> element("#on-call-member-#{ctx.alex.id}") |> render() =~ until
      refute has_element?(lv, "#on-call-members", "Night shift")

      lv = open(ctx.admin, ctx.team, view: "off")
      assert names(lv) == ["Avery Kowal", "Dana Lee"]
      refute has_element?(lv, "#on-call-count")
      avery = lv |> element("#on-call-member-#{ctx.avery.id}") |> render() |> text()
      assert avery =~ "Search manager"
      assert avery =~ "Skiing with family"
      assert avery =~ ~r/\d\d:\d\d/

      dana = lv |> element("#on-call-member-#{ctx.dana.id}") |> render() |> text()
      assert dana =~ "Away until"
      assert dana =~ Service.Format.date_medium(ctx.back)
      refute dana =~ ~r/\d\d:\d\d/
      refute render(lv) =~ "Surgery"
    end

    test "a member, and a team admin viewing as one, get only who is on each list", ctx do
      viewing_as = view_as(ctx.admin, ctx.team, ctx.sam)

      for conn <- [ctx.member, viewing_as], view <- ["on", "off"] do
        lv = open(conn, ctx.team, view: view)
        html = render(lv)
        assert html =~ "Role"

        for private <- [
              "Until",
              "until",
              "Note",
              "Skiing",
              "Night shift",
              "Away",
              "away",
              "Surgery"
            ],
            do: refute(html =~ private, "#{view} shows #{private}")

        refute html =~ ~r/\d\d:\d\d/
        refute html =~ Service.Format.date_short(ctx.back)
      end

      lv = open(ctx.member, ctx.team, view: "off")
      assert names(lv) == ["Avery Kowal", "Dana Lee"]
    end
  end

  describe "the Group filter" do
    test "narrows both lists and their tiles, never Yours", ctx do
      off(ctx.avery, -1, 5)
      off(ctx.sam, 5, 6)
      group = group_fixture(ctx.team, %{title: "Rope team"})
      for member <- [ctx.avery, ctx.alex], do: group_member_fixture(group, member)

      for {conn, on} <- [{ctx.admin, []}, {ctx.member, [view: "on"]}] do
        lv = open(conn, ctx.team, on)
        assert current(lv) == "2 On call"
        yours = tile(lv, "yours")

        lv
        |> element("#on-call-filter")
        |> render_change(%{"form" => %{"group" => to_string(group.id)}})

        assert_patch(lv, ~p"/teams/#{ctx.team}/on-call?#{Enum.concat(on, group: group.id)}")
        assert current(lv) == "1 On call"
        assert tile(lv, "off") == "1 Off call"
        assert tile(lv, "yours") == yours
        assert names(lv) == ["Alex Chen"]

        lv |> element("#on-call-view-off") |> render_click()
        assert names(lv) == ["Avery Kowal"]
      end

      lv = open(ctx.member, ctx.team, view: "yours", group: group.id)
      assert current(lv) == "1 Yours"
      refute has_element?(lv, "#on-call-filter")
    end

    test "another team's group shows nobody", ctx do
      other_team = team_fixture()
      theirs = group_fixture(other_team, %{title: "Their group"})
      group_member_fixture(theirs, member_fixture(other_team))
      group_fixture(ctx.team, %{title: "Ours"})

      lv = open(ctx.admin, ctx.team, group: theirs.id)
      assert current(lv) == "0 On call"
      assert tile(lv, "off") == "0 Off call"
      assert names(lv) == []
      assert has_element?(lv, "#nobody-on-call", "No members match")
      refute render(lv) =~ "Their group"
    end
  end

  describe "Yours" do
    test "counts times, not days: one now, one coming, and an away period to come", ctx do
      today = today(ctx.team)
      off(ctx.sam, -1, 5, %{note: "Skiing with family"})
      off(ctx.sam, 72, 80, %{note: "Family day"})
      off(ctx.sam, -80, -72, %{note: "Last week"})
      away_period_fixture(ctx.sam, Date.add(today, 30), Date.add(today, 40), %{reason: "Surgery"})
      off(ctx.avery, 10, 20, %{note: "Not Sam's"})

      lv = open(ctx.member, ctx.team)
      assert current(lv) == "3 Yours"

      now = lv |> element("#on-call-now") |> render() |> text()

      assert now =~
               ~r/^Now Off call until [A-Z][a-z]{2} [A-Z][a-z]{2} \d+, \d\d:\d\d Skiing with family$/

      upcoming = lv |> element("#on-call-times") |> render() |> text()
      assert upcoming =~ "Family day"
      assert upcoming =~ "You will be away."

      span = today |> Date.add(30) |> Service.Format.date_medium_span(Date.add(today, 40))
      assert upcoming =~ span
      refute has_element?(lv, "#on-call-now button, #on-call-upcoming button")
      for other <- ["Surgery", "Not Sam", "Last week"], do: refute(render(lv) =~ other)
    end

    test "with nothing coming, says so", ctx do
      lv = open(ctx.member, ctx.team)
      assert lv |> element("#on-call-now") |> render() |> text() == "Now On call"
      assert has_element?(lv, "#on-call-upcoming", "No upcoming off call times.")
    end

    test "a repeat of 10 days is one, for its next day", ctx do
      day = fn n, repeat_id ->
        off(ctx.sam, 24 * n - 1, 24 * n + 1, %{
          d4h_duty_id: 100 + n,
          d4h_repeat_id: repeat_id,
          note: "Day #{n}"
        })
      end

      days = for n <- 0..9, do: day.(n, 100)

      lv = open(ctx.member, ctx.team)
      assert current(lv) == "1 Yours"
      assert lv |> element("#on-call-times") |> render() |> text() =~ "Day 1"
      refute lv |> element("#on-call-times") |> render() |> text() =~ "Day 2"

      # Its first day has ended.
      ended = [starts_at: in_hours(-5), ends_at: in_hours(-3)]
      days |> hd() |> Ecto.Changeset.change(ended) |> Repo.update!()

      assert ctx.member |> open(ctx.team) |> current() == "1 Yours"

      # The first day deleted in D4H: the next is every other day's parent.
      days |> hd() |> Repo.delete!()
      Repo.update_all(App.Model.OffCallTime, set: [d4h_repeat_id: 101])
      assert ctx.member |> open(ctx.team) |> current() == "1 Yours"
    end

    test "their own away period, now", ctx do
      last_day = ctx.team |> today() |> Date.add(20)
      away_period_fixture(ctx.sam, Date.add(last_day, -30), last_day, %{reason: "Surgery"})

      lv = open(ctx.member, ctx.team)
      assert current(lv) == "1 Yours"

      assert lv |> element("#on-call-now") |> render() |> text() ==
               "Now Off call until #{Service.Format.date_medium(last_day)} You are away. Back early? Tell a team admin."

      assert has_element?(lv, "#on-call-upcoming", "No upcoming off call times.")
      refute render(lv) =~ "Surgery"
    end

    test "a member D4H starts off call sees their on call times", ctx do
      ctx.sam |> Ecto.Changeset.change(starts_off_call: true) |> Repo.update!()
      today = today(ctx.team)
      away_period_fixture(ctx.sam, Date.add(today, 30), Date.add(today, 40))

      lv = open(ctx.member, ctx.team)
      assert current(lv) == "0 Yours"

      assert has_element?(
               lv,
               "#on-call-lead",
               "You are off call unless you add on call time in D4H."
             )

      assert lv |> element("#on-call-now") |> render() |> text() == "Now Off call"
      upcoming = lv |> element("#on-call-upcoming") |> render() |> text()
      assert upcoming == "Upcoming on call No upcoming on call times."

      off(ctx.sam, -1, 5, %{type: :on, note: "Covering"})
      off(ctx.sam, 48, 60, %{type: :on, note: "Holiday cover"})

      lv = open(ctx.member, ctx.team)
      assert current(lv) == "2 Yours"
      assert lv |> element("#on-call-now") |> render() |> text() =~ "Now On call until"
      assert has_element?(lv, "#on-call-upcoming h2", "Upcoming on call")
      assert has_element?(lv, "#on-call-times", "Holiday cover")
      refute has_element?(lv, "#on-call-times", "You will be away.")
    end
  end
end
