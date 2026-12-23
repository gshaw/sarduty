defmodule Web.OnCallLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.DutyStub
  alias App.Model.OffCallTime
  alias App.Operation.AddOffCallTime
  alias App.Operation.ChangeOffCallTime
  alias App.Operation.MatchOffCall
  alias App.Repo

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

  defp set(record, changes),
    do: record |> Repo.reload!() |> Ecto.Changeset.change(changes) |> Repo.update!()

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
    test "is not found while it is off, and needs nothing from D4H", ctx do
      for d4h <- [true, false, nil] do
        set(ctx.team, on_call_enabled: false, d4h_on_call: d4h)

        for conn <- [ctx.member, ctx.admin],
            do: assert_raise(Web.Status.NotFound, fn -> open(conn, ctx.team) end)

        set(ctx.team, on_call_enabled: true)
        for conn <- [ctx.member, ctx.admin], do: assert(open(conn, ctx.team))
      end
    end

    test "opens on a SAR Duty Records team, which D4H never answers for" do
      %{user: user, team: team} = records_team_with_user_fixture()
      set(team, on_call_enabled: true)
      lv = build_conn() |> log_in_user(user) |> open(team)
      assert has_element?(lv, "#on-call-add", "Add off call")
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
      skiing = off(ctx.sam, -1, 5, %{note: "Skiing with family"})
      family = off(ctx.sam, 72, 80, %{note: "Family day"})
      off(ctx.sam, -80, -72, %{note: "Last week"})
      away_period_fixture(ctx.sam, Date.add(today, 30), Date.add(today, 40), %{reason: "Surgery"})
      off(ctx.avery, 10, 20, %{note: "Not Sam's"})
      d4h_off_call_list_fixture(ctx.sam, [skiing, family])

      lv = open(ctx.member, ctx.team)
      assert current(lv) == "3 Yours"

      now = lv |> element("#on-call-now") |> render() |> text()

      assert now =~
               ~r/^Now Off call until [A-Z][a-z]{2} [A-Z][a-z]{2} \d+, \d\d:\d\d Skiing with family End off call$/

      upcoming = lv |> element("#on-call-times") |> render() |> text()
      assert upcoming =~ "Family day"
      assert upcoming =~ "You will be away."

      span = today |> Date.add(30) |> Service.Format.date_medium_span(Date.add(today, 40))
      assert upcoming =~ span
      assert has_element?(lv, "#change-off-call-#{family.id}", "Change")
      refute has_element?(lv, "#on-call-times", "D4H")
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
          d4h_repeat_id: repeat_id,
          note: "Day #{n}"
        })
      end

      days = for n <- 0..9, do: day.(n, 100)

      lv = open(ctx.member, ctx.team)
      assert current(lv) == "1 Yours"
      assert lv |> element("#on-call-times") |> render() |> text() =~ "Day 1"
      refute lv |> element("#on-call-times") |> render() |> text() =~ "Day 2"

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

  describe "Add off call" do
    test "is the page's first button, for a team admin and a member, on every tab", ctx do
      for conn <- [ctx.member, ctx.admin], view <- ["on", "off", "yours"] do
        lv = open(conn, ctx.team, view: view)
        add = "/teams/#{ctx.team.subdomain}/on-call/new"
        assert has_element?(lv, "#on-call-actions .btn-primary#on-call-add[href^='#{add}']")
      end
    end

    test "is not there for a member who cannot have any", ctx do
      set(ctx.sam, starts_off_call: true)
      refute ctx.member |> open(ctx.team) |> has_element?("#on-call-add")
      assert ctx.admin |> open(ctx.team) |> has_element?("#on-call-add")
    end
  end

  describe "End off call" do
    test "ends every time that covers now, and a weekly time keeps its later days", ctx do
      set(ctx.team, d4h_on_call: false)
      once = off(ctx.sam, -2, 30, %{note: "Skiing"})

      weekly =
        weekly_off_call_time_fixture(ctx.sam, %{
          days: Enum.to_list(1..7),
          start_time: ~T[00:00:00],
          finish_time: ~T[00:00:00]
        })

      lv = open(ctx.member, ctx.team)
      assert current(lv) == "2 Yours"

      assert has_element?(
               lv,
               "#end-off-call[data-confirm='End off call? You are on call from now. Every other day of the weekly time stays.']"
             )

      lv |> element("#end-off-call") |> render_click()
      assert render(lv) =~ "Off call ended."
      assert current(lv) == "1 Yours"
      assert lv |> element("#on-call-now") |> render() |> text() =~ ~r/^Now On call until /
      refute has_element?(lv, "#end-off-call")
      assert has_element?(lv, "#on-call-times", "Every day, 00:00–00:00")

      assert DateTime.diff(DateTime.utc_now(), Repo.reload!(once).ends_at) in 0..5
      assert Repo.reload!(weekly).skipped_on == [today(ctx.team)]
      # Tomorrow's is still there.
      now = DateTime.utc_now()

      [next | _] =
        weekly |> Repo.reload!() |> OffCallTime.stretches(ctx.team.timezone, now)

      assert next.on == ctx.team |> today() |> Date.add(1)
    end

    test "is not there while they are away, during a D4H repeat, or for one who starts off call",
         ctx do
      time = off(ctx.sam, -1, 5)
      assert ctx.member |> open(ctx.team) |> has_element?("#end-off-call")

      set(time, d4h_repeat_id: 9)
      refute ctx.member |> open(ctx.team) |> has_element?("#end-off-call")

      set(time, d4h_repeat_id: nil)
      set(ctx.sam, starts_off_call: true)
      refute ctx.member |> open(ctx.team) |> has_element?("#end-off-call")

      set(ctx.sam, starts_off_call: false)
      lv = open(ctx.member, ctx.team)
      away_period_fixture(ctx.sam, today(ctx.team), today(ctx.team))
      refute ctx.member |> open(ctx.team) |> has_element?("#end-off-call")

      # One left open from before the away period ends nothing, and says why.
      Req.Test.stub(App.Adapter.D4H, &Req.Test.transport_error(&1, :timeout))
      lv |> element("#end-off-call") |> render_click()
      assert render(lv) =~ "An away period or a repeat keeps Sam Rivera off call."
      assert Repo.reload!(time).ends_at == time.ends_at
    end

    test "a team admin viewing as the member can't, and a page left open while it went off says so",
         ctx do
      Req.Test.stub(App.Adapter.D4H, fn _conn -> flunk("asked D4H") end)
      time = off(ctx.sam, -1, 5)

      lv = ctx.admin |> view_as(ctx.team, ctx.sam) |> open(ctx.team)
      assert has_element?(lv, "#end-off-call[disabled]")
      render_click(lv, "end-off-call", %{})
      assert Repo.reload!(time).ends_at == time.ends_at

      lv = open(ctx.member, ctx.team)
      set(ctx.team, on_call_enabled: false)
      lv |> element("#end-off-call") |> render_click()
      flash = assert_redirect(lv, ~p"/teams/#{ctx.team}")
      assert flash["error"] == "On call is turned off."
      assert Repo.reload!(time).ends_at == time.ends_at
    end
  end

  describe "the times on Yours" do
    test "each has Change, and a D4H repeat says where to change it", ctx do
      once = off(ctx.sam, 30, 40)
      off(ctx.sam, 60, 70, %{d4h_repeat_id: 4})

      weekly =
        weekly_off_call_time_fixture(ctx.sam, %{last_on: ctx.team |> today() |> Date.add(40)})

      lv = open(ctx.member, ctx.team)

      for time <- [once, weekly] do
        edit = "/teams/#{ctx.team.subdomain}/on-call/#{time.id}/edit"
        assert has_element?(lv, "#change-off-call-#{time.id}[href='#{edit}']", "Change")
      end

      assert has_element?(lv, "#on-call-times tr", "Change it in D4H.")
      until = ctx.team |> today() |> Date.add(40) |> Service.Format.date_short()
      assert has_element?(lv, "#on-call-times", "Weekdays, 07:00–16:00, until #{until}")
    end
  end

  # What R52 says until D4H matches, and that it goes with the sync that sends it.
  describe "what D4H does not have" do
    setup ctx do
      d4h = DutyStub.start()
      DutyStub.stub(d4h)
      team = set(ctx.team, d4h_access_key: "key")
      d4h_off_call_list_fixture(ctx.sam, [])
      %{team: team, d4h: d4h}
    end

    defp add(ctx, from, to) do
      fields = %{starts_at: in_hours(from), ends_at: in_hours(to), note: nil}

      {:ok, time} =
        AddOffCallTime.call(ctx.team, ctx.sam.id, fields, ctx.sam, ctx.sam_user)

      time
    end

    defp sync(ctx) do
      ctx.team |> Repo.reload!() |> MatchOffCall.all(nil, DateTime.utc_now())
    end

    test "a new time says so, under Now or in its row, until a sync sends it", ctx do
      DutyStub.fail(ctx.d4h, :down)
      add(ctx, -1, 5)
      add(ctx, 30, 40)

      lv = open(ctx.member, ctx.team)

      assert lv |> element("#on-call-now-waiting") |> render() |> text() ==
               "D4H does not have it yet."

      assert has_element?(lv, "#on-call-times .off-call-waiting", "D4H does not have it yet.")

      DutyStub.fail(ctx.d4h, :none)
      DutyStub.requests(ctx.d4h)
      sync(ctx)
      assert length(DutyStub.writes(ctx.d4h)) == 2

      lv = open(ctx.member, ctx.team)
      refute has_element?(lv, "#on-call-now-waiting")
      refute has_element?(lv, ".off-call-waiting")
      assert current(lv) == "2 Yours"
    end

    test "one ended here has a row of its own, in no count, and keeps nobody off call", ctx do
      add(ctx, -1, 5)
      DutyStub.fail(ctx.d4h, :down)

      lv = open(ctx.member, ctx.team)
      lv |> element("#end-off-call") |> render_click()
      assert current(lv) == "0 Yours"
      assert lv |> element("#on-call-now") |> render() |> text() == "Now On call"
      refute has_element?(lv, "#on-call-upcoming", "No upcoming off call times.")

      assert has_element?(lv, "#on-call-times .off-call-waiting", "D4H still has this time.")
      refute has_element?(lv, "#on-call-times a")

      lv = open(ctx.admin, ctx.team)
      assert "Sam Rivera" in names(lv)

      DutyStub.fail(ctx.d4h, :none)
      sync(ctx)
      lv = open(ctx.member, ctx.team)
      assert has_element?(lv, "#on-call-upcoming", "No upcoming off call times.")
      refute render(lv) =~ "D4H still"
    end

    test "with a weekly time that covers now, ending the other leaves them off call by it", ctx do
      weekly =
        weekly_off_call_time_fixture(ctx.sam, %{
          days: Enum.to_list(1..7),
          start_time: ~T[00:00:00],
          finish_time: ~T[00:00:00]
        })

      time = add(ctx, -1, 30)
      DutyStub.fail(ctx.d4h, :down)

      {:ok, _time} =
        ChangeOffCallTime.delete(ctx.team, time.id, ctx.sam, ctx.sam_user)

      lv = open(ctx.member, ctx.team)
      assert lv |> element("#on-call-now") |> render() |> text() =~ "Now Off call"
      assert current(lv) == "1 Yours"
      refute has_element?(lv, ".off-call-waiting", "D4H still has this time.")
      assert Repo.reload!(weekly).skipped_on == []
    end
  end

  test "turning the switch off hides the page and deletes nothing, and on shows the same", ctx do
    set(ctx.team, d4h_on_call: false)
    off(ctx.sam, -1, 5, %{note: "Skiing"})
    weekly_off_call_time_fixture(ctx.sam)
    before = ctx.member |> open(ctx.team) |> element("#on-call-upcoming") |> render()
    rows = Repo.aggregate(OffCallTime, :count)

    set(ctx.team, on_call_enabled: false)
    assert_raise Web.Status.NotFound, fn -> open(ctx.member, ctx.team) end
    {:ok, dashboard, _html} = live(ctx.member, ~p"/teams/#{ctx.team}")
    refute has_element?(dashboard, "#to-do-off-call")
    refute has_element?(dashboard, "#side-nav-on-call")
    assert Repo.aggregate(OffCallTime, :count) == rows

    set(ctx.team, on_call_enabled: true)
    lv = open(ctx.member, ctx.team)
    assert has_element?(lv, "#on-call-now-note", "Skiing")
    assert lv |> element("#on-call-upcoming") |> render() == before
  end

  test "the Dashboard says a member is off call, and links to Yours", ctx do
    set(ctx.team, d4h_on_call: false)
    time = off(ctx.sam, -1, 5)
    {:ok, lv, _html} = live(ctx.member, ~p"/teams/#{ctx.team}")
    until = Service.Format.datetime_coming_up(time.ends_at, DateTime.utc_now(), ctx.team.timezone)

    assert lv |> element("#to-do-off-call") |> render() |> text() ==
             "You are off call until #{until} Back early? End off call so the team can call you."

    yours = "/teams/#{ctx.team.subdomain}/on-call?view=yours"
    assert has_element?(lv, "#to-do-off-call a[href='#{yours}']")
    assert open(ctx.member, ctx.team, view: "yours")

    today = today(ctx.team)
    away_period_fixture(ctx.sam, today, Date.add(today, 9))
    {:ok, lv, _html} = live(ctx.member, ~p"/teams/#{ctx.team}")
    assert has_element?(lv, "#to-do-off-call")
    refute has_element?(lv, "#to-do-off-call", "Back early?")
  end
end
