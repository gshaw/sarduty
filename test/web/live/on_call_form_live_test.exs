defmodule Web.OnCallFormLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.DutyStub
  alias App.Model.OffCallTime
  alias App.Repo
  alias Service.Convert

  @zone "America/Vancouver"

  # A team with nothing in D4H, unless a test says so with `in_d4h/1`.
  setup do
    %{team: team, member: quinn, user: quinn_user} =
      member_with_login_fixture(%{name: "Quinn Laval"})

    team = set(team, on_call_enabled: true, timezone: @zone, d4h_access_key: "key")
    alex_user = App.AccountsFixtures.user_fixture()
    alex = manager_fixture(team, %{email: alex_user.email, name: "Alex Chen"})

    %{
      team: team,
      quinn: quinn,
      alex: alex,
      quinn_user: quinn_user,
      member: log_in_user(build_conn(), quinn_user),
      admin: log_in_user(build_conn(), alex_user)
    }
  end

  defp set(record, changes),
    do: record |> Repo.reload!() |> Ecto.Changeset.change(changes) |> Repo.update!()

  defp in_d4h(ctx) do
    d4h = DutyStub.start()
    DutyStub.stub(d4h)
    team = set(ctx.team, d4h_on_call: true)
    # What D4H has is read already, so a save has nothing else to take.
    for member <- [ctx.quinn, ctx.alex], do: d4h_off_call_list_fixture(member, [])
    Map.merge(ctx, %{team: team, d4h: d4h})
  end

  defp new(conn, team, params \\ []) do
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/on-call/new?#{params}")
    lv
  end

  defp edit(conn, team, time, params \\ []) do
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/on-call/#{time}/edit?#{params}")
    lv
  end

  defp change(lv, fields),
    do: lv |> form("#off-call-form", off_call: fields) |> render_change()

  defp save(lv, fields \\ %{}),
    do: lv |> form("#off-call-form", off_call: fields) |> render_submit()

  defp weekly(lv, fields) do
    change(lv, %{often: "weekly"})
    save(lv, fields)
  end

  defp text(lv, selector),
    do: lv |> element(selector) |> render() |> LazyHTML.from_fragment() |> words()

  defp words(html), do: html |> LazyHTML.text() |> String.split() |> Enum.join(" ")

  defp nodes(lv, selector),
    do: lv |> render() |> LazyHTML.from_fragment() |> LazyHTML.query(selector)

  defp until_labels(lv),
    do:
      lv |> nodes("#off-call-form label:has(input[name='off_call[until]'])") |> Enum.map(&words/1)

  defp until(lv),
    do:
      lv |> nodes("input[name='off_call[until]'][checked]") |> LazyHTML.attribute("value") |> hd()

  defp value(lv, id), do: lv |> nodes("##{id}") |> LazyHTML.attribute("value") |> List.first()

  defp errors(lv),
    do: lv |> nodes("#off-call-form .text-danger-text") |> Enum.map(&words/1) |> Enum.uniq()

  # The summary's link lands on a box that is there.
  defp assert_linked(lv, says) do
    link = "#off_call-errors a"
    assert text(lv, link) == says
    [box] = lv |> nodes(link) |> LazyHTML.attribute("href")
    assert has_element?(lv, "#off-call-form input#{box}")
  end

  defp day(from_today), do: today() |> Date.add(from_today) |> Date.to_iso8601()
  defp today, do: Service.Period.today(DateTime.utc_now(), @zone)

  # The next Saturday at least a week away, so its days read the same all year.
  defp saturday do
    day = Date.add(today(), 7)
    Date.add(day, 6 - Date.day_of_week(day, :sunday) + 1)
  end

  defp box(date, time), do: "#{Date.to_iso8601(date)}T#{time}"

  defp at(date, time), do: Convert.local_to_utc(date, Time.from_iso8601!("#{time}:00"), @zone)

  defp in_hours(hours), do: :second |> DateTime.utc_now() |> DateTime.add(hours, :hour)

  defp times, do: OffCallTime |> Repo.all() |> Enum.sort_by(& &1.id)

  describe "Add off call" do
    test "a member adds their own once, and D4H gets it", ctx do
      ctx = in_d4h(ctx)
      lv = new(ctx.member, ctx.team)
      refute has_element?(lv, "#off-call-lead")
      refute has_element?(lv, "#off_call_member_id")
      day = saturday()

      change(lv, %{starts_at: box(day, "08:00")})
      save(lv, %{until: box(Date.add(day, 1), "18:00"), note: " Skiing with family "})

      flash = assert_redirect(lv, ~p"/teams/#{ctx.team}/on-call?view=yours")
      assert flash["info"] == "Off call time added."

      assert [%{type: :off, note: "Skiing with family"} = time] = times()
      assert time.member_id == ctx.quinn.id
      assert time.created_by_user_id == ctx.quinn_user.id
      hours = {at(day, "08:00"), at(Date.add(day, 1), "18:00")}
      assert {time.starts_at, time.ends_at} == hours
      assert DutyStub.hours(ctx.d4h, ctx.quinn) == [hours]

      lv = ctx.member |> live(~p"/teams/#{ctx.team}/on-call") |> elem(1)
      assert text(lv, "#on-call-times") =~ "Skiing with family"
      refute has_element?(lv, "#on-call-times", "D4H")
    end

    test "every week, for the days picked, and D4H gets the next 2 weeks of them", ctx do
      ctx = in_d4h(ctx)
      lv = new(ctx.member, ctx.team)
      html = change(lv, %{often: "weekly"})
      refute html =~ "Off call until"
      assert value(lv, "off_call_last_on") == today() |> Date.shift(month: 3) |> to_string()
      assert text(lv, "#off-call-form") =~ "You are on call again after this day."

      change(lv, %{start_time: "18:00", finish_time: "07:00"})
      assert text(lv, "#off-call-form") =~ "The last night starts on this day."

      tomorrow = Date.add(today(), 1)

      save(lv, %{
        days: [Date.day_of_week(tomorrow)],
        start_time: "09:00",
        finish_time: "17:00",
        last_on: day(60)
      })

      assert_redirect(lv, ~p"/teams/#{ctx.team}/on-call?view=yours")
      assert [%{starts_at: nil, days: [_day], start_time: ~T[09:00:00]}] = times()

      assert DutyStub.hours(ctx.d4h, ctx.quinn) ==
               for(
                 week <- 0..1,
                 day = Date.add(tomorrow, 7 * week),
                 do: {at(day, "09:00"), at(day, "17:00")}
               )
    end

    test "a team admin's form starts with Member, and nobody is picked", ctx do
      retired = member_fixture(ctx.team, %{name: "Rae Retired", d4h_status: "RETIRED"})
      bot = member_fixture(ctx.team, %{name: "Truck Bot", not_a_person: true})
      off = member_fixture(ctx.team, %{name: "Olive Off", starts_off_call: true})

      lv = new(ctx.admin, ctx.team)
      options = lv |> nodes("#off_call_member_id option") |> Enum.map(&words/1)
      # Olive starts off call only in D4H, and this team has no on call there.
      assert options == ["Select a member", "Alex Chen", "Olive Off", "Quinn Laval"]
      assert save(lv) =~ "Select a member."
      assert times() == []

      ctx = in_d4h(ctx)
      lv = new(ctx.admin, ctx.team)
      refute has_element?(lv, "#off_call_member_id option", "Olive Off")

      for member <- [retired, bot, off],
          do:
            assert_raise(Web.Status.NotFound, fn ->
              new(ctx.admin, ctx.team, member: member.id)
            end)

      # Someone else's page sends the id by hand.
      render_submit(lv, "save", %{"off_call" => %{"member_id" => "#{bot.id}"}})
      assert has_element?(lv, "#off-call-form", "Select a member.")
      assert times() == []
    end

    test "opened from a member's page, a team admin's form has them picked, and goes back there",
         ctx do
      lv = new(ctx.admin, ctx.team, member: ctx.quinn.id, tab: "chores")
      assert has_element?(lv, "#off_call_member_id option[selected]", "Quinn Laval")

      assert text(lv, "#off-call-lead") ==
               "Your team sees this in SAR Duty. Other apps do not, so they can still contact them. " <>
                 "To leave them out of everything, add an away period."

      away = "/teams/#{ctx.team.subdomain}/members/#{ctx.quinn.id}/standing/away/new"
      assert has_element?(lv, "#off-call-add-away[href='#{away}']")

      chores = "/teams/#{ctx.team.subdomain}/members/#{ctx.quinn.id}/chores"
      assert has_element?(lv, "#off-call-cancel[href='#{chores}']")

      save(lv)
      flash = assert_redirect(lv, ~p"/teams/#{ctx.team}/members/#{ctx.quinn}/standing")
      assert flash["info"] == "Off call time added."
      assert [%{member_id: member_id}] = times()
      assert member_id == ctx.quinn.id
    end

    test "Cancel goes back to On call as it was, its view and its group", ctx do
      group = group_fixture(ctx.team, %{title: "Rope team"})
      page = "/teams/#{ctx.team.subdomain}/on-call"

      for {conn, was} <- [
            {ctx.admin, "?view=off&group=#{group.id}"},
            {ctx.admin, "?group=#{group.id}"},
            {ctx.member, "?view=on&group=#{group.id}"},
            {ctx.admin, ""}
          ] do
        {:ok, lv, _html} = live(conn, page <> was)

        {:ok, lv, _html} =
          lv |> element("#on-call-add") |> render_click() |> follow_redirect(conn)

        assert has_element?(lv, "#off-call-cancel[href='#{page <> was}']")
      end

      lv = new(ctx.admin, ctx.team, view: "gone", group: "ropes")
      assert has_element?(lv, "#off-call-cancel[href='#{page}']")
    end

    test "the lead says who sees it, and says nothing to a member D4H has a copy for", ctx do
      assert ctx.member |> new(ctx.team) |> text("#off-call-lead") ==
               "Your team sees this in SAR Duty. Other apps do not, so they can still contact you."

      lv = new(ctx.admin, ctx.team)
      refute text(lv, "#off-call-lead") =~ "away"
      change(lv, %{often: "weekly"})
      assert text(lv, "#off-call-form") =~ "They are on call again after this day."

      ctx = in_d4h(ctx)
      refute ctx.member |> new(ctx.team) |> has_element?("#off-call-lead")
      lv = new(ctx.admin, ctx.team)
      refute has_element?(lv, "#off-call-lead")
      change(lv, %{member_id: ctx.quinn.id})

      assert text(lv, "#off-call-lead") ==
               "To leave them out of everything, add an away period."
    end

    test "a team that D4H never sees sends nothing", ctx do
      Req.Test.stub(App.Adapter.D4H, fn _conn -> flunk("asked D4H") end)
      lv = new(ctx.member, ctx.team)
      save(lv)
      assert_redirect(lv, ~p"/teams/#{ctx.team}/on-call?view=yours")
      assert [_time] = times()
      lv = ctx.member |> live(~p"/teams/#{ctx.team}/on-call") |> elem(1)
      refute has_element?(lv, "#on-call-now-waiting")
      refute render(lv) =~ "D4H"
    end
  end

  describe "Until" do
    test "offers the next three of 06:00 and 18:00 after Start, with the first picked", ctx do
      lv = new(ctx.member, ctx.team)
      sat = saturday()
      sun = Date.add(sat, 1)
      day = &"#{Service.Format.datetime_coming_up(at(&1, &2), DateTime.utc_now(), @zone)}"

      change(lv, %{starts_at: box(sat, "08:00")})

      assert until_labels(lv) ==
               [day.(sat, "18:00"), day.(sun, "06:00"), day.(sun, "18:00"), "Another time"]

      assert hd(until_labels(lv)) =~ ~r/^Sat /
      assert until(lv) == box(sat, "18:00")

      change(lv, %{starts_at: box(sat, "18:00")})
      assert hd(until_labels(lv)) == day.(sun, "06:00")
      assert until(lv) == box(sun, "06:00")
    end

    test "Another time opens a box that starts from what was picked", ctx do
      lv = new(ctx.member, ctx.team)
      sat = saturday()
      change(lv, %{starts_at: box(sat, "08:00")})
      refute has_element?(lv, "#off_call_ends_at")
      change(lv, %{until: "another"})
      assert value(lv, "off_call_ends_at") == box(sat, "18:00")

      save(lv, %{ends_at: box(sat, "12:30")})
      assert_redirect(lv, ~p"/teams/#{ctx.team}/on-call?view=yours")
      assert [%{ends_at: ends_at}] = times()
      assert ends_at == at(sat, "12:30")
    end

    test "a form left open for 5 minutes with Start as it was saves", ctx do
      lv = new(ctx.member, ctx.team)
      # Five minutes on, Start is 5 minutes ago.
      earlier = DateTime.utc_now() |> DateTime.add(-5, :minute)
      {date, time} = Convert.utc_to_local(earlier, @zone)
      start = box(date, Calendar.strftime(time, "%H:%M"))
      change(lv, %{starts_at: start})
      save(lv)
      assert_redirect(lv, ~p"/teams/#{ctx.team}/on-call?view=yours")
      assert [%{starts_at: starts_at}] = times()
      assert DateTime.diff(DateTime.utc_now(), starts_at, :minute) in 5..6
    end
  end

  describe "what it refuses" do
    test "once, at the field, and in the summary", ctx do
      day = saturday()

      for {fields, says} <- [
            {%{starts_at: ""}, "Enter a date and time."},
            {%{until: "another", ends_at: ""}, "Enter a date and time."},
            {%{until: "another", ends_at: box(Date.add(day, -1), "12:00")},
             "Enter a time after the start."},
            {%{note: String.duplicate("a", 61)}, "Keep the note under 60 characters."}
          ] do
        lv = new(ctx.member, ctx.team)
        change(lv, %{starts_at: box(day, "08:00")})
        if fields[:until], do: change(lv, Map.take(fields, [:until]))
        save(lv, fields)
        assert errors(lv) == [says]
        assert_linked(lv, says)
      end

      lv = new(ctx.member, ctx.team)
      change(lv, %{until: "another"})
      over = Date.add(today(), -5)
      save(lv, %{starts_at: box(over, "08:00"), ends_at: box(over, "12:00")})
      assert errors(lv) == ["Enter a time that is still to come."]
      assert times() == []
    end

    test "every week, at the field", ctx do
      ok = %{
        days: [1],
        start_time: "07:00",
        finish_time: "16:00",
        last_on: day(30)
      }

      # The one day of the week that is neither today nor yesterday, whose last day is today.
      later = today() |> Date.add(2) |> Date.day_of_week()

      for {fields, says} <- [
            {%{days: []}, "Select at least one day."},
            {%{start_time: ""}, "Enter a time."},
            {%{finish_time: ""}, "Enter a time."},
            {%{last_on: ""}, "Enter today or a later day."},
            {%{last_on: day(-1)}, "Enter today or a later day."},
            {%{days: [later], last_on: day(0)},
             "Enter a last day on or after the first of these days."}
          ] do
        lv = new(ctx.member, ctx.team)
        weekly(lv, Map.merge(ok, fields))
        assert errors(lv) == [says]
        assert_linked(lv, says)
      end

      assert times() == []
    end

    # As a browser sends it, with `_unused_` beside each box nobody has touched.
    test "marks a box only once someone has used it", ctx do
      lv = new(ctx.member, ctx.team)
      change(lv, %{often: "weekly"})
      blank = %{"often" => "weekly", "start_time" => "", "finish_time" => "", "days" => [""]}

      untouched =
        for field <- ~w(start_time finish_time days), into: %{}, do: {"_unused_" <> field, ""}

      sent = Map.merge(blank, untouched)
      render_change(lv, "validate", %{"off_call" => sent})
      assert errors(lv) == []

      render_change(lv, "validate", %{"off_call" => Map.delete(sent, "_unused_start_time")})
      assert errors(lv) == ["Enter a time."]
    end
  end

  describe "Change off call time" do
    test "changes a time's end and note, here and in D4H", ctx do
      ctx = in_d4h(ctx)
      day = saturday()
      starts_at = at(day, "08:00")

      time =
        off_call_time_fixture(ctx.quinn, %{
          starts_at: starts_at,
          ends_at: at(day, "18:00"),
          note: "Skiing"
        })

      lv = edit(ctx.member, ctx.team, time)
      assert has_element?(lv, "h1", "Change off call time")
      refute has_element?(lv, "input[name='off_call[often]']")
      refute has_element?(lv, "#off-call-member")
      assert until(lv) == box(day, "18:00")
      assert value(lv, "off_call_note") == "Skiing"
      yours = "/teams/#{ctx.team.subdomain}/on-call?view=yours"
      assert has_element?(lv, "#off-call-cancel[href='#{yours}']")

      change(lv, %{until: "another"})
      save(lv, %{ends_at: box(day, "20:00"), note: "Hockey"})
      flash = assert_redirect(lv, ~p"/teams/#{ctx.team}/on-call?view=yours")
      assert flash["info"] == "Off call time saved."

      assert %{note: "Hockey", ends_at: ends_at} = Repo.reload!(time)
      assert ends_at == at(day, "20:00")
      assert DutyStub.hours(ctx.d4h, ctx.quinn) == [{starts_at, ends_at}]
    end

    test "changes a weekly time", ctx do
      time = weekly_off_call_time_fixture(ctx.quinn, %{note: "Work"})
      lv = edit(ctx.member, ctx.team, time)

      checked =
        lv |> nodes("input[name='off_call[days][]'][checked]") |> LazyHTML.attribute("value")

      assert checked == ~w(1 2 3 4 5)
      assert value(lv, "off_call_start_time") =~ "07:00"

      save(lv, %{days: [2, 4]})
      assert_redirect(lv, ~p"/teams/#{ctx.team}/on-call?view=yours")
      assert %{days: [2, 4], start_time: ~T[07:00:00], note: "Work"} = Repo.reload!(time)
    end

    test "Delete asks first, and deletes it here and in D4H", ctx do
      ctx = in_d4h(ctx)
      lv = new(ctx.member, ctx.team)
      save(lv)
      assert_redirect(lv, ~p"/teams/#{ctx.team}/on-call?view=yours")
      assert [time] = times()
      assert [_hours] = DutyStub.hours(ctx.d4h, ctx.quinn)

      lv = edit(ctx.member, ctx.team, time)

      assert lv |> nodes("#off-call-delete") |> LazyHTML.attribute("data-confirm") |> hd() =~
               ~r/^Delete .+\? You are on call then, unless another time covers it\.$/

      lv |> element("#off-call-delete") |> render_click()
      flash = assert_redirect(lv, ~p"/teams/#{ctx.team}/on-call?view=yours")
      assert flash["info"] == "Off call time deleted."

      assert OffCallTime.open_for_member(ctx.team, ctx.quinn, DateTime.utc_now()) == []
      now = DateTime.utc_now()

      assert [] ==
               for(
                 {_, ends_at} <- DutyStub.hours(ctx.d4h, ctx.quinn),
                 DateTime.after?(ends_at, now),
                 do: ends_at
               )
    end

    test "a team admin changes anyone's, and it goes back to their Standing tab", ctx do
      time = off_call_time_fixture(ctx.quinn)
      lv = edit(ctx.admin, ctx.team, time, tab: "standing")
      assert text(lv, "#off-call-member") == "MemberQuinn Laval"
      assert has_element?(lv, "#off-call-delete[data-confirm*='Quinn Laval is on call then']")

      save(lv, %{note: "Skiing"})
      assert_redirect(lv, ~p"/teams/#{ctx.team}/members/#{ctx.quinn}/standing")
      assert %{note: "Skiing"} = Repo.reload!(time)
    end

    test "a time over by now needs a new end, also to save only its note", ctx do
      once = off_call_time_fixture(ctx.quinn, %{starts_at: in_hours(-5), ends_at: in_hours(-1)})
      weekly = weekly_off_call_time_fixture(ctx.quinn, %{last_on: Date.add(today(), -1)})

      for {time, says} <- [
            {once, "Enter a time that is still to come."},
            {weekly, "Enter today or a later day."}
          ] do
        lv = edit(ctx.member, ctx.team, time)
        save(lv, %{note: "Hockey"})
        assert errors(lv) == [says]
        assert_linked(lv, says)
      end

      assert Enum.map(times(), & &1.note) == [nil, nil]
    end

    test "a time deleted while the form was open says so", ctx do
      time = off_call_time_fixture(ctx.quinn)

      for {who, back} <- [
            {ctx.member, ~p"/teams/#{ctx.team}/on-call?view=yours"},
            {ctx.admin, ~p"/teams/#{ctx.team}/members/#{ctx.quinn}/standing"}
          ] do
        time = set(time, removed_at: nil)
        lv = edit(who, ctx.team, time)
        set(time, removed_at: DateTime.utc_now(:second))
        save(lv, %{note: "Late"})
        assert assert_redirect(lv, back)["error"] == "That off call time was deleted already."
        assert Repo.reload!(time).note == nil
      end
    end
  end

  describe "who can (R54)" do
    test "nobody reaches someone else's time, a D4H repeat, or one deleted here, by its URL",
         ctx do
      theirs = off_call_time_fixture(ctx.alex)
      repeat = off_call_time_fixture(ctx.quinn, %{d4h_repeat_id: 7})
      removed = off_call_time_fixture(ctx.quinn, %{removed_at: DateTime.utc_now(:second)})
      own = off_call_time_fixture(ctx.quinn)

      other = %{member_logins: true} |> team_fixture() |> set(on_call_enabled: true)
      other_time = off_call_time_fixture(member_fixture(other))

      for {conn, time} <- [
            {ctx.member, theirs},
            {ctx.member, repeat},
            {ctx.member, removed},
            {ctx.member, other_time},
            {ctx.admin, repeat},
            {ctx.admin, other_time}
          ],
          do: assert_raise(Web.Status.NotFound, fn -> edit(conn, ctx.team, time) end)

      # A member's address for someone else adds their own all the same.
      lv = new(ctx.member, ctx.team, member: ctx.alex.id)
      save(lv)
      assert_redirect(lv, ~p"/teams/#{ctx.team}/on-call?view=yours")
      assert List.last(times()).member_id == ctx.quinn.id

      # A team admin of another team has no way in.
      other_admin = App.AccountsFixtures.user_fixture()
      manager_fixture(other, %{email: other_admin.email})
      conn = log_in_user(build_conn(), other_admin)
      assert_raise Web.Status.NotFound, fn -> edit(conn, ctx.team, own) end
      assert_raise Web.Status.NotFound, fn -> edit(conn, other, own) end
      assert Repo.reload!(own)
    end

    test "a member's events change only their own", ctx do
      theirs = off_call_time_fixture(ctx.alex, %{note: "Alex's"})
      own = off_call_time_fixture(ctx.quinn)
      lv = edit(ctx.member, ctx.team, own)

      # An id by hand is not read: the page's own time is the one.
      render_click(lv, "delete", %{"id" => theirs.id})
      assert_redirect(lv, ~p"/teams/#{ctx.team}/on-call?view=yours")
      assert Repo.reload!(theirs).removed_at == nil

      assert Repo.reload(own) == nil

      lv = new(ctx.member, ctx.team)
      fields = %{"member_id" => "#{ctx.alex.id}", "until" => box(Date.add(today(), 9), "18:00")}
      render_submit(lv, "save", %{"off_call" => fields})
      assert List.last(times()).member_id == ctx.quinn.id
    end

    test "a team admin viewing as a member sees the form and sends nothing", ctx do
      Req.Test.stub(App.Adapter.D4H, fn _conn -> flunk("asked D4H") end)
      time = off_call_time_fixture(ctx.quinn, %{note: "Skiing"})
      conn = ctx.admin |> post(~p"/teams/#{ctx.team}/members/#{ctx.quinn}/view-as") |> recycle()

      lv = new(conn, ctx.team)
      assert has_element?(lv, "#off-call-save[disabled]")
      render_submit(lv, "save", %{"off_call" => %{}})

      lv = edit(conn, ctx.team, time)
      assert has_element?(lv, "#off-call-save[disabled]")
      assert has_element?(lv, "#off-call-delete[disabled]")
      render_submit(lv, "save", %{"off_call" => %{"note" => "Hockey"}})
      render_click(lv, "delete", %{})

      assert [%{note: "Skiing", removed_at: nil}] = times()
    end

    test "nobody adds for a member who can't have it", ctx do
      ctx = in_d4h(ctx)

      for change <- [
            [d4h_status: "RETIRED", left_at: in_hours(-1)],
            [not_a_person: true],
            [starts_off_call: true]
          ] do
        time = off_call_time_fixture(ctx.quinn)
        was = ctx.quinn |> Repo.reload!() |> Map.take(Keyword.keys(change))
        set(ctx.quinn, change)

        assert_raise Web.Status.NotFound, fn ->
          new(ctx.admin, ctx.team, member: ctx.quinn.id)
        end

        assert_raise Web.Status.NotFound, fn -> edit(ctx.admin, ctx.team, time) end
        set(ctx.quinn, was)
        assert edit(ctx.admin, ctx.team, time)
      end
    end

    test "a form left open saves nothing, goes back, and says why", ctx do
      cannot = "Quinn Laval cannot have off call time."
      time = off_call_time_fixture(ctx.quinn, %{note: "Skiing"})
      standing = ~p"/teams/#{ctx.team}/members/#{ctx.quinn}/standing"

      for {record, change, says} <- [
            {ctx.team, [on_call_enabled: false], "On call is turned off."},
            {ctx.quinn, [d4h_status: "RETIRED", left_at: in_hours(-1)], cannot},
            {ctx.quinn, [not_a_person: true], cannot}
          ],
          open <- [
            &{new(ctx.admin, ctx.team, member: ctx.quinn.id), &1},
            &{edit(ctx.admin, ctx.team, time), &1}
          ] do
        was = record |> Repo.reload!() |> Map.take(Keyword.keys(change))
        {lv, _} = open.(nil)
        set(record, change)
        save(lv, %{note: "Late"})
        assert assert_redirect(lv, standing)["error"] == says
        set(record, was)
      end

      assert [%{note: "Skiing", removed_at: nil}] = times()

      # A member's own form goes to a page they still have.
      lv = new(ctx.member, ctx.team)
      set(ctx.team, on_call_enabled: false)
      save(lv)
      assert assert_redirect(lv, ~p"/teams/#{ctx.team}")["error"] == "On call is turned off."
      set(ctx.team, on_call_enabled: true)

      lv = edit(ctx.member, ctx.team, time)
      set(ctx.quinn, not_a_person: true)
      lv |> element("#off-call-delete") |> render_click()
      assert assert_redirect(lv, ~p"/teams/#{ctx.team}/on-call")["error"] == cannot
      assert [%{removed_at: nil}] = times()
    end

    test "is not found while On call is off", ctx do
      time = off_call_time_fixture(ctx.quinn)
      set(ctx.team, on_call_enabled: false)

      for conn <- [ctx.member, ctx.admin] do
        assert_raise Web.Status.NotFound, fn -> new(conn, ctx.team) end
        assert_raise Web.Status.NotFound, fn -> edit(conn, ctx.team, time) end
      end
    end
  end
end
