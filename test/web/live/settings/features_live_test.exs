defmodule Web.Settings.FeaturesLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest
  import Swoosh.TestAssertions

  alias App.Accounts
  alias App.DutyStub
  alias App.Model.Event
  alias App.Model.Member
  alias App.Model.MemberCard
  alias App.Model.OffCallTime
  alias App.Model.PhotoAsk
  alias App.Model.SafetyReport
  alias App.Model.Team
  alias App.Model.WhiteboardNote
  alias App.Operation.AskForPhoto
  alias App.Operation.IssueEveryMemberCard
  alias App.Repo

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture(%{team: %{d4h_access_key: "team-key"}})
    %{conn: log_in_user(conn, user), user: user, team: team}
  end

  defp open(conn, team), do: live(conn, ~p"/teams/#{team}/settings/features")

  defp set(team, changes),
    do: team |> Repo.reload!() |> Ecto.Changeset.change(changes) |> Repo.update!()

  defp flip(lv, feature), do: lv |> element("#feature-#{feature}") |> render_click()

  test "member logins are off until a team admin turns them on, and then members may log in",
       %{conn: conn, team: team} do
    member = member_fixture(team, %{d4h_permission: 2})
    refute Accounts.may_log_in?(member.email)

    {:ok, lv, _html} = open(conn, team)
    assert has_element?(lv, ".tabs a[aria-current=page]", "Features")
    refute has_element?(lv, "#feature-member-logins[checked]")

    flip(lv, "member-logins")
    assert Repo.reload!(team).member_logins
    assert Accounts.may_log_in?(member.email)
    assert Event.get_last(:member_logins_turned_on).team_id == team.id
    assert has_element?(lv, "#feature-member-logins[checked][data-confirm]")

    flip(lv, "member-logins")
    refute Repo.reload!(team).member_logins
    refute Accounts.may_log_in?(member.email)
  end

  test "chores and certificates wait on member logins, and keep their switch while it is off",
       %{conn: conn, team: team} do
    {:ok, lv, _html} = open(conn, team)
    assert has_element?(lv, "#feature-chores[disabled]")
    assert has_element?(lv, "#feature-certificates[disabled]")

    flip(lv, "member-logins")
    flip(lv, "chores")
    assert team |> Repo.reload!() |> Team.chores?()
    assert has_element?(lv, ".tabs a", "Chore categories")
    assert has_element?(lv, "a[href='/teams/#{team.subdomain}/settings/chore-categories']")

    assert %{data: %{"feature" => "chores"}} = Event.get_last(:feature_turned_on)

    flip(lv, "certificates")
    assert team |> Repo.reload!() |> Team.certificates?()
    assert has_element?(lv, "#side-nav-certificates")

    flip(lv, "member-logins")
    team = Repo.reload!(team)
    refute Team.chores?(team)
    assert team.chores_enabled
    refute has_element?(lv, ".tabs a", "Chore categories")
  end

  test "Travel turns on and off (#230)", %{conn: conn, team: team} do
    team = team |> Ecto.Changeset.change(travel_enabled: false) |> Repo.update!()
    refute %Team{}.travel_enabled

    {:ok, lv, _html} = open(conn, team)
    flip(lv, "travel")
    assert Repo.reload!(team).travel_enabled
    assert render(lv) =~ "Travel turned on."
    assert %{data: %{"feature" => "travel"}} = Event.get_last(:feature_turned_on)

    flip(lv, "travel")
    refute Repo.reload!(team).travel_enabled
  end

  test "Files is off on a new team, and turns on and off (#1184)", %{conn: conn, team: team} do
    refute %Team{}.files_enabled

    {:ok, lv, _html} = open(conn, team)
    refute has_element?(lv, "#feature-files[checked]")

    hint = lv |> element("#feature-files-hint") |> render() |> Floki.parse_fragment!()

    assert hint |> Floki.text() |> String.split() |> Enum.join(" ") ==
             "Photos and documents on an activity or an equipment item. Any member adds files to an activity. Only team admins add files to an equipment item."

    flip(lv, "files")
    assert Repo.reload!(team).files_enabled
    assert render(lv) =~ "Files turned on."
    assert %{data: %{"feature" => "files"}} = Event.get_last(:feature_turned_on)

    flip(lv, "files")
    refute Repo.reload!(team).files_enabled
    assert render(lv) =~ "Files turned off."
  end

  test "Checklists is first, off on a new team, and turns on and off (#407)", %{
    conn: conn,
    team: team
  } do
    refute %Team{}.checklists_enabled

    {:ok, lv, html} = open(conn, team)
    refute has_element?(lv, "#feature-checklists[checked]")

    ids =
      html
      |> Floki.parse_document!()
      |> Floki.find("#features [id^=feature-]")
      |> Floki.attribute("id")

    assert "feature-checklists" <> _rest = hd(ids)

    hint = lv |> element("#feature-checklists-hint") |> render() |> Floki.parse_fragment!()

    assert hint |> Floki.text() |> String.split() |> Enum.join(" ") ==
             "Checklists for equipment, run on a phone from a sticker on each item. Team admins mark problems fixed. Still in beta, so how it works will change."

    assert has_element?(lv, "#feature-checklists-beta", "Beta")
    refute has_element?(lv, "#feature-files-beta")

    flip(lv, "checklists")
    assert Repo.reload!(team).checklists_enabled
    assert render(lv) =~ "Checklists turned on."
    assert %{data: %{"feature" => "checklists"}} = Event.get_last(:feature_turned_on)

    flip(lv, "checklists")
    refute Repo.reload!(team).checklists_enabled
    assert render(lv) =~ "Checklists turned off."
  end

  describe "the whiteboard (#515)" do
    setup %{team: team} do
      team = team |> Ecto.Changeset.change(whiteboard_enabled: false) |> Repo.update!()
      %{team: team}
    end

    test "is off on a new team" do
      refute %Team{}.whiteboard_enabled
    end

    test "turning it on reads its notes from D4H", %{conn: conn, team: team} do
      note = %{
        "id" => 7,
        "text" => "Pager test Sunday.",
        "important" => false,
        "owner" => %{"resourceType" => "Team", "id" => 1},
        "archivedAt" => "2099-01-01T08:00:00Z",
        "createdAt" => "2026-10-20T16:00:00Z",
        "updatedAt" => "2026-10-20T16:00:00Z"
      }

      Req.Test.stub(App.Adapter.D4H, &Req.Test.json(&1, %{"results" => [note], "totalSize" => 1}))

      {:ok, lv, _html} = open(conn, team)
      flip(lv, "whiteboard")
      render_async(lv)

      team = Repo.reload!(team)
      assert Team.whiteboard?(team)
      assert [%{text: "Pager test Sunday."}] = WhiteboardNote.live(team, DateTime.utc_now())
      assert has_element?(lv, "#side-nav-whiteboard")
      refute has_element?(lv, "#whiteboard-off-in-d4h")
    end

    test "says so when D4H has the module off", %{conn: conn, team: team} do
      Req.Test.stub(App.Adapter.D4H, fn conn ->
        conn |> Plug.Conn.put_status(403) |> Req.Test.json(%{"title" => "Forbidden"})
      end)

      {:ok, lv, _html} = open(conn, team)
      flip(lv, "whiteboard")
      render_async(lv)

      team = Repo.reload!(team)
      assert team.whiteboard_enabled
      refute Team.whiteboard?(team)
      assert has_element?(lv, "#whiteboard-off-in-d4h")
      refute has_element?(lv, "#side-nav-whiteboard")
    end
  end

  describe "On call (#1267)" do
    defp received do
      receive do
        {:d4h, method, on?} -> [{method, on?} | received()]
      after
        0 -> []
      end
    end

    defp hint(lv) do
      lv
      |> element("#feature-on-call-hint")
      |> render()
      |> Floki.parse_fragment!()
      |> Floki.text()
      |> String.split()
      |> Enum.join(" ")
    end

    test "a team with it off in D4H, and one on SAR Duty Records, ask nothing",
         %{conn: conn, team: team} do
      Req.Test.stub(App.Adapter.D4H, fn _conn -> flunk("asked D4H") end)
      %{user: records_user, team: records_team} = records_team_with_user_fixture()

      for {conn, team} <- [
            {conn, set(team, d4h_on_call: false)},
            {log_in_user(build_conn(), records_user), records_team}
          ] do
        {:ok, lv, _html} = open(conn, team)
        flip(lv, "on-call")
        assert render_async(lv) =~ "On call turned on."
        assert team |> Repo.reload!() |> Team.on_call?()
        assert has_element?(lv, "#side-nav-on-call")
        assert hint(lv) =~ "Other apps do not see it."
      end
    end

    # Turned off in D4H since the night's ask, or a key without the right to on call on a
    # team that has never had an answer: the page needs only the switch.
    test "a team D4H turns out not to have it for gets it all the same",
         %{conn: conn, team: team} do
      for {known, answer, after_it} <- [
            {true, &DutyStub.module_off/1, false},
            {nil, &DutyStub.module_off/1, false},
            {nil, &DutyStub.no_right/1, nil}
          ] do
        set(team, on_call_enabled: false, d4h_on_call: known)
        Req.Test.stub(App.Adapter.D4H, answer)

        {:ok, lv, _html} = open(conn, team)
        flip(lv, "on-call")
        assert render_async(lv) =~ "On call turned on."
        assert %{on_call_enabled: true, d4h_on_call: ^after_it} = Repo.reload!(team)
        assert hint(lv) =~ "Other apps do not see it."
      end
    end

    test "every team has the switch, before Safety reports, and it says who sees the times",
         %{conn: conn, team: team} do
      refute %Team{}.on_call_enabled

      for {answer, who_sees} <- [
            {nil, "Other apps do not see it."},
            {false, "Other apps do not see it."},
            {true, "SAR Duty sends both to D4H."}
          ] do
        set(team, d4h_on_call: answer)
        {:ok, lv, _html} = open(conn, team)

        assert hint(lv) ==
                 "Members say when they are off call, and everyone sees who is on call. " <>
                   "An away period counts as off call. #{who_sees}"
      end

      {:ok, lv, html} = open(conn, team)
      refute has_element?(lv, "#feature-on-call[checked]")

      ids =
        html
        |> Floki.parse_document!()
        |> Floki.find("#features input[id^=feature-]")
        |> Floki.attribute("id")

      at = Enum.find_index(ids, &(&1 == "feature-on-call"))

      assert Enum.slice(ids, at - 1, 3) ==
               ~w(feature-member-photos feature-on-call feature-safety-reports)
    end

    test "turning it on reads the times first, so nobody sees the page without them",
         %{conn: conn, team: team} do
      team = set(team, d4h_on_call: true)
      member = member_fixture(team)
      now = DateTime.utc_now(:second)
      duty = DutyStub.duty(7, member, now, DateTime.add(now, 1, :day), %{"notes" => "Skiing"})
      test = self()

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        send(test, {:d4h, conn.method, Repo.reload!(team).on_call_enabled})
        conn |> Plug.Conn.fetch_query_params() |> DutyStub.answer([duty])
      end)

      {:ok, lv, _html} = open(conn, team)
      refute has_element?(lv, "#side-nav-on-call")
      flip(lv, "on-call")
      assert render_async(lv) =~ "On call turned on."

      assert team |> Repo.reload!() |> Team.on_call?()
      assert [%{note: "Skiing"} = time] = Repo.all(OffCallTime)
      assert has_element?(lv, "#side-nav-on-call")
      refute has_element?(lv, "#on-call-reading")
      assert has_element?(lv, "#feature-on-call[checked]")
      requests = received()
      assert requests != []
      assert Enum.all?(requests, &(&1 == {"GET", false}))

      assert flip(lv, "on-call") =~ "On call turned off."
      refute team |> Repo.reload!() |> Team.on_call?()
      refute has_element?(lv, "#side-nav-on-call")
      assert Repo.reload!(time)
      assert received() == []
    end

    test "a read that fails leaves it off and says why", %{conn: conn, team: team} do
      for {answer, says} <- [
            {&DutyStub.no_right/1, "D4H refused it: Forbidden."},
            {&Req.Test.transport_error(&1, :timeout), "D4H did not answer."}
          ] do
        team = set(team, d4h_on_call: true)
        Req.Test.stub(App.Adapter.D4H, answer)

        {:ok, lv, _html} = open(conn, team)
        flip(lv, "on-call")
        assert render_async(lv) =~ says

        refute Repo.reload!(team).on_call_enabled
        refute has_element?(lv, "#side-nav-on-call")
        refute has_element?(lv, "#feature-on-call[checked]")
        assert has_element?(lv, "#feature-on-call")
      end
    end
  end

  describe "Member photos (#1028)" do
    test "is off on a new team, and needs no member logins" do
      refute %Team{}.member_photos_enabled
      assert Team.member_photos?(%Team{member_photos_enabled: true, member_logins: false})
    end

    # A team without ID cards has never had its photos checked, so the switch asks. It
    # adds no page: photos live on each member's ID card tab.
    test "turning it on checks who has a photo, and adds no link", %{conn: conn, team: team} do
      member = member_fixture(team, %{has_photo: true})
      Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 204, ""))

      {:ok, lv, _html} = open(conn, team)
      refute has_element?(lv, "#feature-member-photos[checked]")

      assert flip(lv, "member-photos") =~ "Member photos turned on."
      render_async(lv)

      assert Repo.reload!(team).member_photos_enabled
      assert %{data: %{"feature" => "member_photos"}} = Event.get_last(:feature_turned_on)
      assert has_element?(lv, "#feature-member-photos[checked]")
      refute has_element?(lv, "#side-nav-photos")
      refute has_element?(lv, "#photos-checking")
      refute Repo.reload!(member).has_photo

      assert flip(lv, "member-photos") =~ "Member photos turned off."
      refute Repo.reload!(team).member_photos_enabled
    end

    test "asks everyone with no photo whom nobody asked, in one confirm",
         %{conn: conn, team: team, user: user} do
      team =
        team
        |> Ecto.Changeset.change(member_photos_enabled: true, id_cards_enabled: true)
        |> Repo.update!()

      eli = member_fixture(team, %{name: "Eli Haddad", has_photo: false})
      jordan = member_fixture(team, %{name: "Jordan Lee", has_photo: false})
      riley = member_fixture(team, %{name: "Riley Okafor", has_photo: false})
      member_fixture(team, %{name: "Robin Tse", has_photo: false, email: nil})
      member_photo_fixture(member_fixture(team, %{name: "Avery Chen", has_photo: false}))
      {:ok, [_ask]} = AskForPhoto.call(team, user, [riley.id], [], DateTime.utc_now())
      assert_email_sent()

      {:ok, lv, _html} = open(conn, team)

      assert has_element?(lv, "#photo-asks", "4 members have no photo. Riley Okafor was asked")
      assert has_element?(lv, "#photo-asks", "Robin Tse has no email, so cannot be asked.")
      report = ~p"/teams/#{team}/reports/members-without-a-photo"
      assert has_element?(lv, ~s|#photo-asks-report[href="#{report}"]|, "Members without a photo")

      button = element(lv, "#ask-photos", "Ask 2 members for a photo")
      html = render(button)
      assert html =~ "Ask 2 members for a photo? Eli Haddad and Jordan Lee each get an email"
      assert html =~ ", so this leaves them out. Robin Tse has no email, so cannot be asked."
      assert html =~ ~s(data-confirm-button="Ask for a photo")
      refute html =~ "data-confirm-check"

      render_click(button)

      assert has_element?(lv, "#flash-info", "Asked 2 members for a photo.")
      asked = PhotoAsk |> Repo.all() |> Enum.map(& &1.member_id) |> Enum.sort()
      assert asked == Enum.sort([eli.id, jordan.id, riley.id])
      assert_email_sent(to: [{"Eli Haddad", eli.email}])
      assert_email_sent(to: [{"Jordan Lee", jordan.email}])

      refute has_element?(lv, "#photo-asks")
      refute has_element?(lv, "#ask-photos")
    end

    test "with ID cards off there is no report to link, and with Member photos off no ask",
         %{conn: conn, team: team} do
      team =
        team
        |> Ecto.Changeset.change(member_photos_enabled: true, id_cards_enabled: false)
        |> Repo.update!()

      member_fixture(team, %{name: "Eli Haddad", has_photo: false})
      {:ok, lv, _html} = open(conn, team)
      assert has_element?(lv, "#photo-asks", "1 member has no photo.")
      refute has_element?(lv, "#photo-asks-report")
      assert has_element?(lv, "#ask-photos", "Ask 1 member for a photo")

      team |> Ecto.Changeset.change(member_photos_enabled: false) |> Repo.update!()
      lv |> element("#ask-photos") |> render_click()
      assert has_element?(lv, "#flash-error", "Member photos is turned off, so nobody was asked.")
      refute has_element?(lv, "#ask-photos")
      assert Repo.all(PhotoAsk) == []

      team |> Ecto.Changeset.change(member_photos_enabled: false) |> Repo.update!()
      {:ok, lv, _html} = open(conn, team)
      refute has_element?(lv, "#photo-asks")
      refute has_element?(lv, "#ask-photos")
    end
  end

  describe "safety reports (#841)" do
    test "are off on a new team" do
      refute %Team{}.safety_reports_enabled
    end

    test "turning them on copies the reports from D4H, and off keeps them",
         %{conn: conn, team: team} do
      Req.Test.stub(App.Adapter.D4H, fn conn ->
        App.SafetyReportStub.answer(conn, %{
          "health-safety-reports" => [App.SafetyReportStub.report(5)]
        })
      end)

      {:ok, lv, _html} = open(conn, team)
      refute has_element?(lv, "#feature-safety-reports[checked]")
      flip(lv, "safety-reports")
      assert render(lv) =~ "Safety reports turned on."
      render_async(lv)

      team = Repo.reload!(team)
      assert Team.safety_reports?(team)
      assert [%{d4h_safety_report_id: 5}] = SafetyReport.accepted(team)
      assert has_element?(lv, "#side-nav-safety-reports")
      refute has_element?(lv, "#safety-reports-off-in-d4h")
      assert %{data: %{"feature" => "safety_reports"}} = Event.get_last(:feature_turned_on)

      flip(lv, "safety-reports")
      refute Repo.reload!(team).safety_reports_enabled
      refute has_element?(lv, "#side-nav-safety-reports")
      assert [_kept] = SafetyReport.accepted(team)
    end

    test "a read that ends after the switch went off leaves it off",
         %{conn: conn, team: team} do
      test = self()

      # The read waits at its first request until the test lets it go.
      Req.Test.stub(App.Adapter.D4H, fn conn ->
        if !Process.get(:released) do
          send(test, {:reading, self()})
          receive do: (:go -> Process.put(:released, true))
        end

        App.SafetyReportStub.answer(conn, %{})
      end)

      {:ok, lv, _html} = open(conn, team)
      flip(lv, "safety-reports")
      assert_receive {:reading, reader}
      flip(lv, "safety-reports")
      send(reader, :go)
      render_async(lv)

      refute Repo.reload!(team).safety_reports_enabled
      refute has_element?(lv, "#feature-safety-reports[checked]")
      refute has_element?(lv, "#side-nav-safety-reports")
    end

    test "says so when D4H has Health and Safety off", %{conn: conn, team: team} do
      safety_report = safety_report_fixture(team)

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        App.SafetyReportStub.answer(conn, %{"health-safety-reports" => 403})
      end)

      {:ok, lv, _html} = open(conn, team)
      flip(lv, "safety-reports")
      render_async(lv)

      team = Repo.reload!(team)
      assert team.safety_reports_enabled
      refute Team.safety_reports?(team)
      assert has_element?(lv, "#feature-safety-reports[checked]")

      assert has_element?(
               lv,
               "#safety-reports-off-in-d4h",
               "D4H has Health and Safety turned off for your team. Turn it on in D4H."
             )

      refute has_element?(lv, "#side-nav-safety-reports")

      assert_error_sent 404, fn -> get(conn, ~p"/teams/#{team}/safety-reports") end

      assert_error_sent 404, fn ->
        get(conn, ~p"/teams/#{team}/safety-reports/#{safety_report.id}")
      end
    end
  end

  describe "Every member gets a card (#893)" do
    setup %{team: team} do
      # The team admin from the setup has a card from the pilot.
      [admin] = Member.get_all(team.id)
      member_card_fixture(admin)
      cameron = member_fixture(team, %{name: "Cameron Ruiz", email: "cameron@example.com"})
      eli = member_fixture(team, %{name: "Eli Haddad", email: nil})
      member_fixture(team, %{name: "Old Timer", left_at: ~U[2020-01-01 00:00:00Z]})
      member_fixture(team, %{name: "Truck", not_a_person: true})
      %{cameron: cameron, eli: eli}
    end

    test "asks first with the counts, then makes a card for each member without one",
         %{conn: conn, team: team, cameron: cameron, eli: eli} do
      {:ok, lv, _html} = open(conn, team)

      assert has_element?(
               lv,
               "#feature-every-member-card[data-confirm='Turn on Every member gets a card? Creates 2 cards and emails 1 member. 1 has no email.'][data-confirm-button='Create 2 cards']"
             )

      assert has_element?(
               lv,
               "#every-member-card-no-email",
               "1 member has no email in D4H, so they get a card but no email: Eli Haddad."
             )

      flip(lv, "every-member-card")

      assert Repo.reload!(team).every_member_card
      assert render(lv) =~ "2 cards created. Emailing them now."
      assert %MemberCard{email_status: :sent} = MemberCard.find_current(team, cameron)
      assert %MemberCard{email_status: nil} = MemberCard.find_current(team, eli)
      assert_received {:email, %{to: [{"Cameron Ruiz", "cameron@example.com"}]}}
      refute_received {:email, _}

      assert %{data: %{"feature" => "every_member_card", "made" => 2}} =
               Event.get_last(:feature_turned_on)

      # Off cancels none, and asks nothing.
      refute has_element?(lv, "#feature-every-member-card[data-confirm]")
      flip(lv, "every-member-card")
      refute Repo.reload!(team).every_member_card
      assert render(lv) =~ "Cards already made stay."
      assert MemberCard.find_current(team, cameron).revoked_at == nil
    end

    test "a member with no photo gets no card yet, and the tab says how many (#1012)",
         %{conn: conn, team: team} do
      riley = member_fixture(team, %{name: "Riley Okafor", has_photo: false})
      {:ok, lv, _html} = open(conn, team)

      assert has_element?(lv, "#feature-every-member-card[data-confirm-button='Create 2 cards']")

      assert has_element?(
               lv,
               "#every-member-card-no-photo",
               "1 member has no photo, so they get no card yet."
             )

      assert has_element?(
               lv,
               ~s{#every-member-card-no-photo-link[href="/teams/#{team.subdomain}/reports/members-without-a-photo"]}
             )

      flip(lv, "every-member-card")
      assert MemberCard.find_current(team, riley) == nil
      # Members who would get a card count; none wait now but Riley.
      assert IssueEveryMemberCard.count_without_photo(team, DateTime.utc_now()) == 1

      riley |> Ecto.Changeset.change(has_photo: true) |> Repo.update!()
      assert team |> Repo.reload!() |> IssueEveryMemberCard.call(DateTime.utc_now()) == 1
      {:ok, lv, _html} = open(conn, team)
      refute has_element?(lv, "#every-member-card-no-photo")
    end

    test "waits on ID cards", %{conn: conn, team: team, user: user} do
      team = team |> Ecto.Changeset.change(id_cards_enabled: false) |> Repo.update!()

      {:ok, lv, _html} = open(conn, team)
      assert has_element?(lv, "#feature-every-member-card[disabled]")
      refute has_element?(lv, "#every-member-card-no-email")

      assert IssueEveryMemberCard.set(team, true, user, DateTime.utc_now()) ==
               {:error, :id_cards_off}
    end
  end

  test "ID cards show as on or off, with no switch: SAR Duty turns them on",
       %{conn: conn, team: team} do
    {:ok, lv, _html} = open(conn, team)
    assert has_element?(lv, "#feature-id-cards .badge", "On")
    refute has_element?(lv, "#feature-id-cards input")
  end

  test "Team forms shows only once SAR Duty turns it on (#1083)", %{conn: conn, team: team} do
    {:ok, lv, _html} = open(conn, team)
    refute has_element?(lv, "#feature-team-forms")

    team |> Ecto.Changeset.change(forms_enabled: true) |> Repo.update!()
    {:ok, lv, _html} = open(conn, team)
    assert has_element?(lv, "#feature-team-forms .badge", "On")
    refute has_element?(lv, "#feature-team-forms input")

    assert has_element?(
             lv,
             "#feature-team-forms a[href='/teams/#{team.subdomain}/settings/forms']"
           )
  end

  test "Features are A to Z, every one shown", %{conn: conn, team: team} do
    team |> Ecto.Changeset.change(forms_enabled: true) |> Repo.update!()
    {:ok, lv, _html} = open(conn, team)

    labels =
      lv
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#features > .switch-row .font-semibold")
      |> Enum.map(&LazyHTML.text/1)

    assert "Team forms" in labels
    assert labels == Enum.sort_by(labels, &String.downcase/1)
  end

  describe "Membership letters (#1260)" do
    @switch "#feature-membership-letters"

    test "turns on and off, and starts off", %{conn: conn, team: team} do
      refute %Team{}.membership_letters_enabled
      team |> signer_fixture() |> set(member_logins: true)
      {:ok, lv, _html} = open(conn, team)

      assert has_element?(lv, "#feature-chores")
      assert has_element?(lv, "#{@switch}:not([disabled]):not([checked])")
      assert has_element?(lv, ".switch-row", "Members get a letter signed by Alex Chen that says")
      refute has_element?(lv, "#membership-letters-needed")

      flip(lv, "membership-letters")
      assert Repo.reload!(team).membership_letters_enabled
      assert render(lv) =~ "Membership letters turned on."

      flip(lv, "membership-letters")
      refute Repo.reload!(team).membership_letters_enabled
      assert render(lv) =~ "Membership letters turned off."
    end

    test "waits on member logins and ID cards, says which, and keeps its value",
         %{conn: conn, team: team} do
      row = ".switch-row:has(#{@switch}[disabled][checked])"
      set(team, membership_letters_enabled: true, id_cards_enabled: false)

      {:ok, lv, _html} = open(conn, team)
      assert has_element?(lv, row, "Turn on member logins first.")
      assert has_element?(lv, row, "Works once ID cards are on.")

      set(Repo.reload!(team), id_cards_enabled: true)
      {:ok, lv, _html} = open(conn, team)
      assert has_element?(lv, row, "Turn on member logins first.")
      refute has_element?(lv, row, "Works once ID cards are on.")

      set(Repo.reload!(team), member_logins: true, id_cards_enabled: false)
      {:ok, lv, _html} = open(conn, team)
      refute has_element?(lv, row, "Turn on member logins first.")
      assert has_element?(lv, row, "Works once ID cards are on.")
    end

    test "names what a letter needs, while ID cards are on", %{conn: conn, team: team} do
      team = team |> signer_fixture() |> set(authorized_by_title: nil)
      refute team.member_logins or team.membership_letters_enabled

      {:ok, lv, _html} = open(conn, team)
      assert has_element?(lv, "#membership-letters-needed", "Needed to publish")
      assert has_element?(lv, "#membership-letters-needed", "without the signer's title")
      assert has_element?(lv, "#membership-letters-needed-fix[href*='/settings/']")

      set(team, authorized_by_name: nil)
      {:ok, lv, _html} = open(conn, team)
      assert has_element?(lv, ".switch-row", "signed by your team's signer that says")
      assert has_element?(lv, "#membership-letters-needed li", "Signer")

      set(team, id_cards_enabled: false)
      {:ok, lv, _html} = open(conn, team)
      refute has_element?(lv, "#membership-letters-needed")
    end
  end
end
