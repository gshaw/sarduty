defmodule Web.MemberStandingLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Adapter.D4H
  alias App.Model.ChangeSetRow
  alias App.Model.GroupMember
  alias App.Model.Member
  alias App.Model.MemberAwayPeriod
  alias App.Model.MemberCheckIn
  alias App.Model.MemberStandingChange
  alias App.Model.NoShow
  alias App.Operation.AddAwayPeriod
  alias App.Operation.DeleteAwayPeriod
  alias App.Operation.DeleteCheckIn
  alias App.Operation.EndAwayPeriod
  alias App.Operation.RecordCheckIn
  alias App.Operation.RefreshD4HData.Progress
  alias App.Operation.RefreshD4HData.UpsertMembers
  alias App.Operation.SetGroupMembers
  alias App.RecordsStub
  alias App.Repo

  defp today(team), do: Service.Period.today(DateTime.utc_now(), team.timezone)
  defp day(team, days_from_today), do: team |> today() |> Date.add(days_from_today)

  # Retired on a day `days_from_today`, its start on the team's clock as the sync keeps it.
  defp retired_fixture(team, days_from_today, attrs \\ %{}) do
    left_at = team |> day(days_from_today) |> Service.Convert.day_start(team.timezone)
    member_fixture(team, Map.merge(%{d4h_status: "RETIRED", left_at: left_at}, attrs))
  end

  defp sync_member(member, d4h_fields \\ %{}) do
    fields = Map.merge(%{"name" => member.name, "permission" => nil}, d4h_fields)
    json = RecordsStub.member_json(member.d4h_member_id, fields)
    RecordsStub.stub(fn _method, _path, _body -> {200, %{}} end, %{"/members" => [json]})
    team = Repo.preload(member, :team).team
    team |> D4H.build_context_from_team() |> UpsertMembers.call(team, Progress.quiet(team.id))
  end

  defp open_tab(conn, team, member) do
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/standing")
    lv
  end

  defp texts(lv, selector) do
    for node <- lv |> render() |> LazyHTML.from_document() |> LazyHTML.query(selector),
        do: node |> LazyHTML.text() |> String.split() |> Enum.join(" ")
  end

  defp sections(lv) do
    lv
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("main > section")
    |> LazyHTML.attribute("id")
  end

  test "a member with no away period is active, and the header shows no badge", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team)

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/standing")

    assert has_element?(lv, "#standing-now", "Active")
    refute has_element?(lv, "#member-head-standing")
    assert has_element?(lv, "#no-away-periods")
  end

  test "adding an away period makes the member away, and the history records it",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team)
    ends_on = day(team, 30)

    conn = log_in_user(conn, user)
    {:ok, tab, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/standing")
    refute has_element?(tab, "#away-form")
    assert has_element?(tab, "#away-periods .page-actions-row #add-away.btn-primary")
    assert has_element?(tab, "#record-check-in.btn-secondary")
    assert tab |> render() |> Web.MainButtons.problems() == []
    assert has_element?(tab, "#member-actions #member-actions-add-away", "Add away period")
    assert has_element?(tab, "#member-actions #member-actions-record-check-in", "Record check-in")

    # Its own page, from the tab (#1053), and back.
    {:ok, page, _html} = tab |> element("#add-away") |> render_click() |> follow_redirect(conn)
    assert has_element?(page, "h1", "Add an away period for #{member.name}")

    {:ok, lv, html} =
      page
      |> form("#away-form",
        away: %{
          starts_on: today(team),
          ends_on: ends_on,
          reason: "  Parental leave  "
        }
      )
      |> render_submit()
      |> follow_redirect(conn, ~p"/teams/#{team}/members/#{member.id}/standing")

    assert html =~ "Away period added."

    assert has_element?(
             lv,
             "#standing-now",
             "Away until #{Service.Format.date_long(ends_on)} (Parental leave)"
           )

    assert has_element?(lv, "#away-period-list", "Parental leave")

    assert has_element?(
             lv,
             "#member-head-standing.badge-warning",
             "Away until #{Service.Format.date_short(ends_on)}"
           )

    assert [%MemberStandingChange{action: :away_added, user_id: user_id}] =
             Repo.all(MemberStandingChange)

    assert user_id == user.id

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/history")

    assert has_element?(lv, "#member-history", "Away period added: Parental leave")
  end

  test "an away period needs a short reason", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team)

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/standing/away/new")

    away = %{starts_on: today(team), ends_on: day(team, 30)}

    html = lv |> form("#away-form", away: Map.put(away, :reason, "")) |> render_submit()
    assert html =~ "Enter a reason, such as Parental leave."

    html =
      lv
      |> form("#away-form", away: Map.put(away, :reason, String.duplicate("a", 61)))
      |> render_submit()

    assert html =~ "Keep the reason under 60 characters."
    assert Repo.all(MemberAwayPeriod) == []
  end

  test "an away period needs a last day on or after the first", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team)

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/standing/away/new")

    html =
      lv
      |> form("#away-form",
        away: %{starts_on: today(team), ends_on: day(team, -1), reason: "leave"}
      )
      |> render_submit()

    assert html =~ "Enter a last day on or after the first."
    assert Repo.all(MemberAwayPeriod) == []
  end

  test "ending a current away period early makes the member active today", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team)
    period = away_period_fixture(member, day(team, -10), day(team, 10))

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/standing")

    assert has_element?(lv, "#standing-now", "Away until")
    lv |> element("#end-away-#{period.id}") |> render_click()

    assert has_element?(lv, "#standing-now", "Active")
    assert Repo.reload!(period).ends_on == day(team, -1)
    refute has_element?(lv, "#end-away-#{period.id}")
  end

  test "deleting an away period keeps a record in the history", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team)
    period = away_period_fixture(member, today(team), day(team, 10))

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/standing")

    refute has_element?(lv, "#end-away-#{period.id}")
    lv |> element("#delete-away-#{period.id}") |> render_click()

    assert has_element?(lv, "#standing-now", "Active")
    assert Repo.all(MemberAwayPeriod) == []
    assert [%MemberStandingChange{action: :away_deleted}] = Repo.all(MemberStandingChange)
  end

  test "not a person wins over an away period", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team, %{not_a_person: true})
    away_period_fixture(member, today(team), day(team, 10))

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/standing")

    assert has_element?(lv, "#standing-now", "Not a person")
  end

  test "a bot's tab is Change standing alone, and it gets no away period or check-in (#1053)",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team, %{name: "Duty pager", not_a_person: true})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/standing")

    assert has_element?(lv, "#standing", "A bot or a shared account.")
    assert has_element?(lv, "#mark-person[data-confirm*='Mark Duty pager as a person?']")
    assert has_element?(lv, "#mark-retired")
    refute has_element?(lv, "#standing-hint")
    assert sections(lv) == ["standing"]

    params = %{"starts_on" => today(team), "ends_on" => day(team, 10), "reason" => "Leave"}
    assert AddAwayPeriod.call(team, member.id, user, params) == :not_a_person
    assert Repo.all(MemberAwayPeriod) == []

    check_in = %{"checked_in_on" => today(team)}
    assert RecordCheckIn.call(team, member.id, user, check_in) == :not_a_person
    assert Repo.all(MemberCheckIn) == []
  end

  test "a bot's rows still show, without the forms", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team)
    away_period_fixture(member, day(team, -20), day(team, -10))

    {:ok, _check_in} =
      RecordCheckIn.call(team, member.id, user, %{"checked_in_on" => today(team)})

    member |> Ecto.Changeset.change(not_a_person: true) |> Repo.update!()

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/standing")

    assert has_element?(lv, "#away-period-list")
    assert has_element?(lv, "#check-in-list")
    refute has_element?(lv, "#add-away")
    refute has_element?(lv, "#record-check-in")
    refute has_element?(lv, "#member-actions-add-away")
    refute has_element?(lv, "#member-actions-record-check-in")
    refute has_element?(lv, "#no-shows")
  end

  test "a retired member reads Retired and gets no away period or check-in", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team, %{name: "Robin Tse", left_at: ~U[2025-06-01 19:00:00Z]})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/standing")

    assert has_element?(lv, "#standing-now", "Retired")
    assert has_element?(lv, "#retired-on", "Robin Tse retired on June 1, 2025.")
    assert has_element?(lv, "#member-head-standing", "Retired")
    refute has_element?(lv, "#add-away")
    assert has_element?(lv, "#check-ins")
    refute has_element?(lv, "#record-check-in")
    assert has_element?(lv, "#mark-rejoined")
    refute has_element?(lv, "#mark-retired")
    refute has_element?(lv, "#mark-retiring")

    params = %{"starts_on" => today(team), "ends_on" => day(team, 10), "reason" => "Leave"}
    assert AddAwayPeriod.call(team, member.id, user, params) == :retired
    assert Repo.all(MemberAwayPeriod) == []

    check_in = %{"checked_in_on" => today(team)}
    assert RecordCheckIn.call(team, member.id, user, check_in) == :retired
    assert Repo.all(MemberCheckIn) == []
  end

  test "a form page left open while the member retired goes back and says so",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team, %{name: "Robin Tse"})
    conn = log_in_user(conn, user)
    standing = ~p"/teams/#{team}/members/#{member.id}/standing"

    {:ok, lv, _html} = live(conn, standing <> "/check-ins/new")
    member |> Ecto.Changeset.change(left_at: ~U[2025-06-01 19:00:00Z]) |> Repo.update!()

    {:ok, _tab, html} =
      lv
      |> form("#check-in-form", check_in: %{checked_in_on: today(team)})
      |> render_submit()
      |> follow_redirect(conn, standing)

    assert html =~ "Robin Tse is retired."
    assert Repo.all(MemberCheckIn) == []
  end

  test "deleting an away period someone else deleted first says so", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team)
    period = away_period_fixture(member, today(team), day(team, 10))

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/standing")

    {:ok, _period} = DeleteAwayPeriod.call(team, period.id, user)

    assert lv |> element("#delete-away-#{period.id}") |> render_click() =~
             "That away period was deleted already."

    refute has_element?(lv, "#away-period-#{period.id}")
  end

  test "another team's away period cannot be ended or deleted" do
    %{user: user, team: team} = user_with_team_fixture()
    other = member_fixture(team_fixture())
    period = away_period_fixture(other, day(team, -5), day(team, 10))

    assert DeleteAwayPeriod.call(team, period.id, user) == :gone
    assert EndAwayPeriod.call(team, period.id, user) == :gone
    assert Repo.reload(period)
    assert_raise Ecto.NoResultsError, fn -> AddAwayPeriod.call(team, other.id, user, %{}) end
  end

  test "this year's no-shows are listed, with who followed up (#650)",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team, %{name: "Quinn Laval"})
    activity = activity_fixture(team, %{title: "MIT training"})
    no_show = NoShow.record!(activity, member)

    NoShow.set_followed_up(
      team,
      no_show.id,
      {:note, "sick, told the trainer"},
      user,
      DateTime.utc_now()
    )

    team |> activity_fixture() |> NoShow.record!(member_fixture(team))
    year = DateTime.utc_now() |> Service.YearRange.year_in(team.timezone)

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/standing")

    assert texts(lv, "#no-shows h2") == ["No-shows in #{year}"]

    assert texts(lv, "#no-shows p") == [
             "Activities Quinn Laval signed up for and did not arrive at."
           ]

    refute has_element?(lv, "#no-shows-count")
    assert has_element?(lv, "#no-show-#{no_show.id}", "MIT training")
    assert has_element?(lv, "#no-show-#{no_show.id}", "sick, told the trainer")
    assert has_element?(lv, "#no-show-#{no_show.id}", "Followed up by #{user.email}")
  end

  test "No-shows shows only when there is one this year, and counts them from 6",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team)
    conn = log_in_user(conn, user)

    last_year = DateTime.add(DateTime.utc_now(), -366, :day)
    team |> activity_fixture(%{started_at: last_year}) |> NoShow.record!(member)
    team |> activity_fixture() |> NoShow.record!(member_fixture(team))
    refute conn |> open_tab(team, member) |> has_element?("#no-shows")

    for _ <- 1..6, do: team |> activity_fixture() |> NoShow.record!(member)
    lv = open_tab(conn, team, member)
    assert texts(lv, "#no-shows-count") == ["6 no-shows"]
  end

  test "the hints say what an away period and a check-in do", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team, %{name: "Quinn Laval"})
    lv = conn |> log_in_user(user) |> open_tab(team, member)

    assert texts(lv, "#away-periods > .hint") == [
             "Days not to expect Quinn Laval at anything, such as during parental leave. Their attendance clock starts again when they are back, and they never see the reason."
           ]

    assert texts(lv, "#check-ins > .hint") == [
             "Record when you reach a member who has not been coming. It restarts their attendance clock."
           ]
  end

  test "a check-in lists the day, who recorded it, and what they heard", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team)

    conn = log_in_user(conn, user)
    {:ok, tab, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/standing")
    assert has_element?(tab, "#no-check-ins")

    {:ok, page, _html} =
      tab |> element("#record-check-in") |> render_click() |> follow_redirect(conn)

    assert has_element?(page, "h1", "Record a check-in with #{member.name}")

    {:ok, lv, html} =
      page
      |> form("#check-in-form",
        check_in: %{checked_in_on: day(team, -2), note: "Busy with school, back in January."}
      )
      |> render_submit()
      |> follow_redirect(conn, ~p"/teams/#{team}/members/#{member.id}/standing")

    assert html =~ "Check-in recorded."
    assert [check_in] = Repo.all(MemberCheckIn)
    assert check_in.user_id == user.id
    assert check_in.checked_in_on == day(team, -2)

    assert has_element?(lv, "#check-in-#{check_in.id}", "Busy with school, back in January.")
    assert has_element?(lv, "#check-in-#{check_in.id}", "Recorded by #{user.email}")
  end

  test "a check-in recorded by mistake can be deleted", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team)
    {:ok, check_in} = RecordCheckIn.call(team, member.id, user, %{"checked_in_on" => today(team)})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/standing")

    lv |> element("#delete-check-in-#{check_in.id}") |> render_click()

    assert Repo.all(MemberCheckIn) == []
    assert has_element?(lv, "#no-check-ins")
  end

  test "a check-in cannot be in the future", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team)

    {:ok, lv, _html} =
      conn
      |> log_in_user(user)
      |> live(~p"/teams/#{team}/members/#{member.id}/standing/check-ins/new")

    html =
      lv |> form("#check-in-form", check_in: %{checked_in_on: day(team, 1)}) |> render_submit()

    assert html =~ "Enter today or an earlier day."
    assert Repo.all(MemberCheckIn) == []
  end

  test "another team's member cannot be checked in, nor its check-in deleted" do
    %{user: user, team: team} = user_with_team_fixture()
    other_team = team_fixture()
    other = member_fixture(other_team)

    assert_raise Ecto.NoResultsError, fn ->
      RecordCheckIn.call(team, other.id, user, %{"checked_in_on" => today(team)})
    end

    {:ok, check_in} =
      RecordCheckIn.call(other_team, other.id, user, %{"checked_in_on" => today(team)})

    assert DeleteCheckIn.call(team, check_in.id) == :gone
    assert Repo.reload(check_in)
  end

  test "suggests marking a bot, and the buttons mark it not a person and back", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    bot = member_fixture(team, %{name: "Roster Bot", phone: nil, email: nil})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{bot.id}/standing")

    assert has_element?(lv, "#not-a-person-suggestion")

    assert has_element?(
             lv,
             "#mark-not-a-person[data-confirm*='Mark Roster Bot as not a person?']"
           )

    assert lv |> element("#mark-not-a-person") |> render_click() =~
             "Marked Roster Bot as not a person."

    assert Repo.reload!(bot).not_a_person
    assert has_element?(lv, "#standing-now", "Not a person")
    assert [%{action: :not_a_person}] = Repo.all(MemberStandingChange)

    assert lv |> element("#mark-person") |> render_click() =~ "Marked Roster Bot as a person."

    refute Repo.reload!(bot).not_a_person
    assert has_element?(lv, "#mark-not-a-person")
  end

  test "does not suggest marking a member with attendance", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team, %{phone: nil, email: nil})
    attendance_fixture(activity_fixture(team), member)

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/standing")

    refute has_element?(lv, "#not-a-person-suggestion")
  end

  describe "Retiring (#514)" do
    setup do
      %{user: user, team: team} = user_with_team_fixture(%{team: %{d4h_access_key: "key"}})
      leavers = group_fixture(team, %{title: "Leavers"})

      team =
        team
        |> Ecto.Changeset.change(retiring_d4h_group_id: leavers.d4h_group_id)
        |> Repo.update!()

      test = self()

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        send(test, {:d4h, conn.method, conn.request_path})

        case conn.method do
          "POST" ->
            Req.Test.json(conn, %{"id" => 400, "member" => %{"id" => 1}, "group" => %{"id" => 1}})

          _delete ->
            Req.Test.json(conn, %{})
        end
      end)

      %{user: user, team: team, leavers: leavers}
    end

    test "Change standing is last for a member the team expects, and first for anyone else",
         %{conn: conn, user: user, team: team, leavers: leavers} do
      conn = log_in_user(conn, user)
      active = member_fixture(team)
      away = member_fixture(team)
      away_period_fixture(away, today(team), day(team, 10))
      retiring = member_fixture(team)
      group_member_fixture(leavers, retiring)
      retired = member_fixture(team)
      bot = member_fixture(team)

      for member <- [active, away, retiring, retired, bot] do
        away_period_fixture(member, day(team, -40), day(team, -30))
        {:ok, _} = RecordCheckIn.call(team, member.id, user, %{"checked_in_on" => today(team)})
        team |> activity_fixture() |> NoShow.record!(member)
      end

      retired |> Ecto.Changeset.change(d4h_status: "RETIRED") |> Repo.update!()
      bot |> Ecto.Changeset.change(not_a_person: true) |> Repo.update!()

      for member <- [active, away] do
        lv = open_tab(conn, team, member)
        assert sections(lv) == ~w(away-periods check-ins no-shows standing)
      end

      for member <- [retiring, retired, bot] do
        lv = open_tab(conn, team, member)
        assert sections(lv) == ~w(standing away-periods check-ins no-shows)
      end

      lv = open_tab(conn, team, retiring)
      assert has_element?(lv, "#add-away.btn-primary")
      assert has_element?(lv, "#record-check-in.btn-secondary")
    end

    test "each standing has its own buttons, in one row, and its lines",
         %{conn: conn, user: user, team: team, leavers: leavers} do
      conn = log_in_user(conn, user)
      left_at = ~U[2025-06-01 19:00:00Z]
      botlike = %{phone: nil, email: nil}

      member = &member_fixture(team, Map.merge(%{name: "Robin Tse"}, &1))

      retiring = fn attrs ->
        member = member.(attrs)
        group_member_fixture(leavers, member)
        member
      end

      away = member.(%{})
      period = away_period_fixture(away, today(team), day(team, 10))

      retiring_hint =
        "Retiring members cannot log in, and SAR Duty stops counting and contacting them."

      retired_hint =
        "Mark as retired retires them in D4H too, and they keep their attendance and letters."

      person_hint = "Not a person is for a bot or a shared account."
      hint = Enum.join([retiring_hint, retired_hint, person_hint], " ")
      suggestion = "This looks like a bot: no email, no mobile phone, and no attendance."
      retired_on = "Robin Tse retired on June 1, 2025."

      active_buttons = ["Mark as retiring", "Mark as not a person", "Mark as retired"]
      retiring_buttons = ["Mark as not retiring", "Mark as not a person", "Mark as retired"]
      retired_buttons = ["Mark as rejoined", "Mark as not a person"]

      cases = [
        {member.(%{}), active_buttons, ["Active", hint]},
        {member.(botlike), active_buttons, ["Active", suggestion, hint]},
        {away, active_buttons,
         ["Away until #{Service.Format.date_long(period.ends_on)} (#{period.reason})", hint]},
        {retiring.(%{}), retiring_buttons, ["Retiring", "Robin Tse holds no items.", hint]},
        {retiring.(botlike), retiring_buttons,
         ["Retiring", "Robin Tse holds no items.", suggestion, hint]},
        {member.(%{left_at: left_at}), retired_buttons, ["Retired", retired_on, person_hint]},
        {member.(%{d4h_status: "RETIRED"}), retired_buttons, ["Retired", person_hint]},
        {member.(%{left_at: left_at, phone: nil, email: nil}), retired_buttons,
         ["Retired", retired_on, suggestion, person_hint]},
        {member.(%{left_at: left_at, not_a_person: true}),
         ["Mark as rejoined", "Mark as a person"],
         ["Retired", retired_on, "Robin Tse is marked as not a person."]},
        {member.(%{not_a_person: true}), ["Mark as a person", "Mark as retired"],
         [
           "Not a person",
           "A bot or a shared account. It logs in and gets email like any member, as a team admin if it has that access. SAR Duty never counts it or offers it when you pick people."
         ]}
      ]

      for {member, buttons, lines} <- cases do
        lv = open_tab(conn, team, member)
        assert texts(lv, "#standing h2") == ["Change standing"]
        assert texts(lv, "#standing p") == lines
        assert texts(lv, "#standing .form-actions button") == buttons
      end
    end

    test "Mark as retiring adds the member to the team's group, and Remove takes them out",
         %{conn: conn, user: user, team: team, leavers: leavers} do
      team |> Ecto.Changeset.change(member_logins: true, chores_enabled: true) |> Repo.update!()
      member = member_fixture(team, %{name: "Avery Chen"})

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/standing")

      assert has_element?(lv, "#mark-retiring[data-confirm*='Mark Avery Chen as retiring?']")
      assert has_element?(lv, "#member-actions-log-chore")
      assert lv |> sections() |> List.last() == "standing"

      assert lv |> element("#mark-retiring") |> render_click() =~
               "Marked Avery Chen as retiring."

      assert_received {:d4h, "POST", _path}
      assert lv |> sections() |> hd() == "standing"
      assert has_element?(lv, "#standing-now", "Retiring")
      assert has_element?(lv, "#member-head-standing", "Retiring")
      assert has_element?(lv, "#retiring-items", "Avery Chen holds no items.")
      refute has_element?(lv, "#member-actions-log-chore")
      assert GroupMember.get_by(group_id: leavers.id, member_id: member.id)

      assert lv |> element("#unmark-retiring") |> render_click() =~
               "Marked Avery Chen as not retiring."

      assert_received {:d4h, "DELETE", _path}
      assert lv |> sections() |> List.last() == "standing"
      assert has_element?(lv, "#standing-now", "Active")
      assert has_element?(lv, "#member-actions-log-chore")
      refute GroupMember.get_by(group_id: leavers.id, member_id: member.id)
    end

    test "Mark as retiring refuses the team's only team admin, who would be locked out",
         %{conn: conn, user: user, team: team, leavers: leavers} do
      me = Member.get_by(team_id: team.id, email: user.email)

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{me.id}/standing")

      assert has_element?(lv, "#mark-retiring[data-confirm*='log in to SAR Duty']")

      assert lv |> element("#mark-retiring") |> render_click() =~
               "Make another member a team admin first."

      refute_received {:d4h, _method, _path}
      refute GroupMember.get_by(group_id: leavers.id, member_id: me.id)
    end

    test "the Groups tab and adding from Members refuse the only team admin too",
         %{conn: conn, user: user, team: team, leavers: leavers} do
      me = Member.get_by(team_id: team.id, email: user.email)

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{me.id}/groups")

      assert lv |> form("#add-group-form", group_id: leavers.id) |> render_submit() =~
               "Make another member a team admin first."

      assert SetGroupMembers.call(
               team,
               :add,
               leavers.id,
               [me.id],
               user,
               DateTime.utc_now()
             ) ==
               {:error, "Make another member a team admin first."}

      refute_received {:d4h, _method, _path}
      refute GroupMember.get_by(group_id: leavers.id, member_id: me.id)
    end

    test "a retiring member D4H still lets in gets a banner on every tab",
         %{conn: conn, user: user, team: team, leavers: leavers} do
      editor = member_fixture(team, %{name: "Eve Editor", d4h_permission: 1})
      none = member_fixture(team, %{name: "Nia None", d4h_permission: 4})
      group_member_fixture(leavers, editor)
      group_member_fixture(leavers, none)
      conn = log_in_user(conn, user)

      for tab <- ["standing", "groups"] do
        {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{editor.id}/#{tab}")
        assert has_element?(lv, "#retiring-access", "Eve Editor can still log in to D4H")

        assert has_element?(
                 lv,
                 "#retiring-access p",
                 ~r/^\s*They cannot log in to SAR Duty any more\. Set their access to No access in D4H\.\s*$/
               )
      end

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{none.id}/standing")
      refute has_element?(lv, "#retiring-access")
    end

    test "on a Records team, Remove access in the banner saves No access and clears it",
         %{conn: conn, user: user, team: team, leavers: leavers} do
      team = team |> Ecto.Changeset.change(d4h_api_host: D4H.records_host()) |> Repo.update!()
      member = member_fixture(team, %{name: "Sam Rivera", d4h_permission: 3})
      group_member_fixture(leavers, member)
      RecordsStub.stub(fn _method, _path, _body -> {200, RecordsStub.member_json(77)} end)
      conn = log_in_user(conn, user)

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/groups")

      assert texts(lv, "#retiring-access p") == [
               "They cannot log in to SAR Duty any more. Remove their access to SAR Duty Records too."
             ]

      {:ok, lv, html} =
        lv |> element("#remove-access") |> render_click() |> follow_redirect(conn)

      assert html =~ "Removed Sam Rivera&#39;s access to SAR Duty Records."
      refute has_element?(lv, "#retiring-access")

      path = "/members/#{member.d4h_member_id}"
      assert_received {:records, "PATCH", ^path, %{"permission" => 4}}
      assert [%{action: :update_member, status: :applied}] = Repo.all(ChangeSetRow)
      assert Repo.reload!(member).d4h_permission == 4
    end

    test "Records' refusal of Remove access shows, and the banner stays",
         %{conn: conn, user: user, team: team, leavers: leavers} do
      team = team |> Ecto.Changeset.change(d4h_api_host: D4H.records_host()) |> Repo.update!()
      member = member_fixture(team, %{d4h_permission: 3})
      group_member_fixture(leavers, member)
      RecordsStub.stub(fn _method, _path, _body -> {400, %{"title" => "Try again later."}} end)
      conn = log_in_user(conn, user)

      lv = open_tab(conn, team, member)

      {:ok, lv, html} =
        lv |> element("#remove-access") |> render_click() |> follow_redirect(conn)

      assert html =~ "Try again later."
      assert has_element?(lv, "#retiring-access")
    end

    test "Mark as rejoined takes the member out of the Retiring group, so they can log in",
         %{conn: conn, user: user, team: team, leavers: leavers} do
      team = team |> Ecto.Changeset.change(member_logins: true) |> Repo.update!()
      member = retired_fixture(team, -5, %{name: "Robin Tse", d4h_permission: 2})
      %{d4h_group_membership_id: membership_id} = group_member_fixture(leavers, member)
      RecordsStub.stub(fn _method, _path, _body -> {200, RecordsStub.member_json(77)} end)
      lv = conn |> log_in_user(user) |> open_tab(team, member)

      assert lv |> element("#mark-rejoined") |> render_click() =~ "Marked Robin Tse as rejoined."

      path = "/member-group-memberships/#{membership_id}"
      assert_received {:records, "DELETE", ^path, _body}
      assert has_element?(lv, "#standing-now", "Active")
      assert Member.get_login(member.email, member.id, DateTime.utc_now())
    end

    test "Mark as rejoined on a Records team gives back access Remove access took",
         %{conn: conn, user: user, team: team, leavers: leavers} do
      team =
        team
        |> Ecto.Changeset.change(d4h_api_host: D4H.records_host(), member_logins: true)
        |> Repo.update!()

      member = retired_fixture(team, -5, %{d4h_permission: 4})
      group_member_fixture(leavers, member)
      RecordsStub.stub(fn _method, _path, _body -> {200, RecordsStub.member_json(77)} end)
      lv = conn |> log_in_user(user) |> open_tab(team, member)
      refute has_element?(lv, "#mark-rejoined[data-confirm*='No access']")

      lv |> element("#mark-rejoined") |> render_click()

      assert_received {:records, "PATCH", _path, %{"permission" => 2}}
      assert Member.get_login(member.email, member.id, DateTime.utc_now())
    end

    test "a rejoin D4H takes without the group says they are still retiring",
         %{conn: conn, user: user, team: team, leavers: leavers} do
      member = retired_fixture(team, -5, %{name: "Robin Tse", d4h_permission: 4})
      group_member_fixture(leavers, member)

      RecordsStub.stub(fn method, _path, _body ->
        if method == "DELETE",
          do: {400, %{"title" => "Not now."}},
          else: {200, RecordsStub.member_json(77)}
      end)

      lv = conn |> log_in_user(user) |> open_tab(team, member)

      assert has_element?(
               lv,
               "#mark-rejoined[data-confirm*='They cannot log in until you change their No access in D4H.']"
             )

      html = lv |> element("#mark-rejoined") |> render_click()
      assert html =~ "Marked Robin Tse as rejoined."
      assert html =~ "Robin Tse is still retiring:"
      assert html =~ "Select Mark as not retiring."
      assert has_element?(lv, "#unmark-retiring")
    end

    test "says how many items a retiring member holds", %{
      conn: conn,
      user: user,
      team: team,
      leavers: leavers
    } do
      member = member_fixture(team, %{name: "Avery Chen"})
      group_member_fixture(leavers, member)
      for _ <- 1..3, do: equipment_item_fixture(team, %{member_id: member.id})

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/standing")

      assert has_element?(
               lv,
               "#retiring-items",
               "Avery Chen holds 3 items. Get them back and move them in D4H before you retire them."
             )
    end

    test "no retiring buttons without a Retiring group, or for a member not a person", %{
      conn: conn,
      user: user,
      team: team
    } do
      bot = member_fixture(team, %{not_a_person: true})

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{bot.id}/standing")

      refute has_element?(lv, "#mark-retiring")

      team |> Ecto.Changeset.change(retiring_d4h_group_id: nil) |> Repo.update!()
      member = member_fixture(team)

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/standing")

      refute has_element?(lv, "#mark-retiring")
      refute has_element?(lv, "#unmark-retiring")
      refute has_element?(lv, "#standing-hint", "Retiring members")
    end

    test "Mark as not a person works for a retiring member, and undoing it leaves them retiring",
         %{conn: conn, user: user, team: team, leavers: leavers} do
      member = member_fixture(team, %{name: "Sam Rivera"})
      group_member_fixture(leavers, member)
      lv = conn |> log_in_user(user) |> open_tab(team, member)

      assert lv |> element("#mark-not-a-person") |> render_click() =~
               "Marked Sam Rivera as not a person."

      assert Repo.reload!(member).not_a_person
      assert has_element?(lv, "#standing-now", "Not a person")

      assert lv |> element("#mark-person") |> render_click() =~ "Marked Sam Rivera as a person."
      refute Repo.reload!(member).not_a_person
      assert has_element?(lv, "#standing-now", "Retiring")
    end
  end

  # D4H's retire and unretire, from the Standing tab on every team (#1053).
  describe "Mark as retired" do
    setup %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture(%{team: %{d4h_access_key: "key"}})
      RecordsStub.stub(fn _method, _path, _body -> {200, RecordsStub.member_json(77)} end)
      %{conn: log_in_user(conn, user), user: user, team: team}
    end

    test "retires an active member in D4H in one step", %{conn: conn, team: team} do
      member = member_fixture(team, %{name: "Casey Dhillon"})

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/standing")

      assert has_element?(
               lv,
               "#mark-retired[data-confirm='Mark Casey Dhillon as retired today?']"
             )

      assert lv |> element("#mark-retired") |> render_click() =~
               "Marked Casey Dhillon as retired."

      # The team's own day at 00:00 UTC, as D4H keeps it.
      day = "#{today(team)}T00:00:00Z"
      path = "/members/#{member.d4h_member_id}/retire"
      assert_received {:records, "PATCH", ^path, %{"direction" => "RETIRE", "date" => ^day}}
      assert [%{action: :retire_member, status: :applied}] = Repo.all(ChangeSetRow)

      # Written here at once, with no sync, so the tab says it.
      assert has_element?(lv, "#standing-now", "Retired")
      date = team |> today() |> Service.Format.date_long()
      assert has_element?(lv, "#retired-on", "Casey Dhillon retired on #{date}.")
    end

    test "refuses a member who holds any item, whatever its status, and says why",
         %{conn: conn, team: team} do
      member = member_fixture(team, %{name: "Sam Rivera"})
      equipment_item_fixture(team, %{title: "Radio 2", member_id: member.id, status: "lost"})

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/standing")

      html = lv |> element("#mark-retired") |> render_click()
      assert html =~ "Sam Rivera still holds 1 item."
      assert html =~ "Get it back and move it in D4H first."

      refute_received {:records, _method, _path, _body}
      assert Repo.all(ChangeSetRow) == []
    end

    test "refuses the team's only team admin", %{conn: conn, user: user, team: team} do
      me = Member.get_by(team_id: team.id, email: user.email)

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{me.id}/standing")

      assert lv |> element("#mark-retired") |> render_click() =~
               "Make another member a team admin first."

      refute_received {:records, _method, _path, _body}
    end

    test "Mark as rejoined sends D4H's undo of a retire", %{conn: conn, team: team} do
      member = member_fixture(team, %{name: "Robin Tse", d4h_status: "RETIRED"})

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/standing")

      assert lv |> element("#mark-rejoined") |> render_click() =~ "Marked Robin Tse as rejoined."

      path = "/members/#{member.d4h_member_id}/retire"
      assert_received {:records, "PATCH", ^path, %{"direction" => "UNRETIRE"}}
      assert has_element?(lv, "#standing-now", "Active")
    end

    # #1189: so Milestones leave the time retired out of their years on the team.
    test "Mark as rejoined after more than 30 days adds the time retired as an away period, once",
         %{conn: conn, user: user, team: team} do
      member = retired_fixture(team, -120, %{name: "Robin Tse"})

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/standing")

      html = lv |> element("#mark-rejoined") |> render_click()
      {first, last} = {day(team, -120), day(team, -1)}
      assert html =~ "Marked Robin Tse as rejoined."
      assert html =~ "Added #{Service.Format.date_span(first, last)} as an away period."

      assert [period] = Repo.all(MemberAwayPeriod)
      assert {period.reason, period.starts_on, period.ends_on} == {"Retired", first, last}

      assert has_element?(lv, "#away-period-#{period.id}", "Retired")
      user_id = user.id

      assert [%MemberStandingChange{action: :away_added, user_id: ^user_id}] =
               Repo.all(MemberStandingChange)

      sync_member(member)

      assert [_one] = Repo.all(MemberAwayPeriod)
    end

    test "a sync that read the member before Mark as rejoined adds no period again, even after Delete",
         %{conn: conn, team: team} do
      member = retired_fixture(team, -120, %{name: "Robin Tse"})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/standing")
      lv |> element("#mark-rejoined") |> render_click()
      [period] = Repo.all(MemberAwayPeriod)
      lv |> element("#delete-away-#{period.id}") |> render_click()

      sync_member(member, %{"endsAt" => "#{day(team, -120)}T00:00:00Z", "status" => "RETIRED"})
      assert Repo.get!(Member, member.id).left_at == member.left_at
      sync_member(member)
      assert Repo.get!(Member, member.id).left_at == nil

      assert Repo.all(MemberAwayPeriod) == []
    end

    test "a shorter leave from the day they retired still gets the time retired",
         %{conn: conn, team: team} do
      member = retired_fixture(team, -120)
      away_period_fixture(member, day(team, -120), day(team, -90))
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/standing")

      assert lv |> element("#mark-rejoined") |> render_click() =~ "as an away period."

      assert [{"Leave", -90}, {"Retired", -1}] =
               MemberAwayPeriod
               |> Repo.all()
               |> Enum.map(&{&1.reason, Date.diff(&1.ends_on, today(team))})
               |> Enum.sort()
    end

    test "a tab opened before the member rejoined adds no second away period",
         %{conn: conn, team: team} do
      member = retired_fixture(team, -120)
      path = ~p"/teams/#{team}/members/#{member.id}/standing"
      {:ok, stale, _html} = live(conn, path)
      {:ok, lv, _html} = live(conn, path)

      assert lv |> element("#mark-rejoined") |> render_click() =~ "as an away period."
      refute stale |> element("#mark-rejoined") |> render_click() =~ "as an away period."

      assert [_one] = Repo.all(MemberAwayPeriod)
    end

    test "Mark as rejoined adds no away period after 30 days or less, or for a bot",
         %{conn: conn, team: team} do
      short = retired_fixture(team, -30)
      bot = retired_fixture(team, -120, %{not_a_person: true})

      for member <- [short, bot] do
        {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/standing")
        html = lv |> element("#mark-rejoined") |> render_click()
        assert html =~ "Marked #{member.name} as rejoined."
        refute html =~ "as an away period"
      end

      assert Repo.all(MemberAwayPeriod) == []
    end

    test "a SAR Duty Records team retires the same way", %{conn: conn} do
      %{user: user, team: team} = records_team_with_user_fixture(%{d4h_access_key: "sdr_key"})
      member = member_fixture(team)

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/teams/#{team}/members/#{member.id}/standing")

      assert texts(lv, "#standing-hint") == [
               "Mark as retired retires them in SAR Duty Records too, and they keep their attendance and letters. Not a person is for a bot or a shared account."
             ]

      lv |> element("#mark-retired") |> render_click()

      path = "/members/#{member.d4h_member_id}/retire"
      assert_received {:records, "PATCH", ^path, %{"direction" => "RETIRE"}}
    end
  end
end
