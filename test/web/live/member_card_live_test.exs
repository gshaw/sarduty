defmodule Web.MemberCardLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest
  import Swoosh.TestAssertions

  alias App.Model.MemberCard
  alias App.Model.MemberPhoto
  alias App.Model.PassRegistration
  alias App.Model.PhotoAsk
  alias App.Operation.AskForPhoto
  alias App.Operation.IssueEveryMemberCard
  alias App.Operation.IssueMemberCard
  alias App.RecordsStub
  alias App.Repo
  alias App.ViewData.ChangeHistory

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team)
    # Issue and Replace check the photo first (#1012). The team's records have one.
    Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 200, png_fixture(640, 480)))
    %{conn: log_in_user(conn, user), user: user, team: team, member: member}
  end

  test "Issue ID card with no photo makes no card and says why", %{conn: conn, team: team} do
    # The stored photo is gone from the team's records by the click.
    member = member_fixture(team, %{name: "Riley Okafor"})
    Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 404, ""))
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")

    lv |> element("#issue") |> render_click()

    assert MemberCard.find_current(team, member) == nil
    assert has_element?(lv, "#flash-error", "Riley Okafor has no photo.")
    assert has_element?(lv, "#flash-error", "Add one, then try again.")
    refute Repo.reload!(member).has_photo
  end

  # Cancel ID card works on any card, and its confirm says how they get a new one (#1012).
  test "a card holder with no photo can have it cancelled, and the hint says why",
       %{conn: conn, team: team} do
    member = member_fixture(team, %{name: "Riley Okafor", has_photo: false})
    old = member_card_fixture(member)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")

    assert has_element?(lv, "#cancel-card-hint", "Riley Okafor has no photo")
    button = element(lv, "#cancel-card")
    assert render(button) =~ "To give them a new one, add a photo, then select Issue ID card."

    render_click(button)

    assert Repo.reload!(old).revoked_at
    assert MemberCard.find_current(team, member) == nil
    assert has_element?(lv, "#flash-info", "Riley Okafor's ID card cancelled.")
    assert has_element?(lv, "#issue")
  end

  describe "with Member photos on (#1028)" do
    setup %{team: team} do
      %{team: team |> Ecto.Changeset.change(member_photos_enabled: true) |> Repo.update!()}
    end

    defp add_photo_path(team, member),
      do: ~p"/teams/#{team}/members/#{member.id}/photo?#{[from: "card"]}"

    test "a member with no photo gets the line and Add a photo, in Issue ID card's place",
         %{conn: conn, team: team} do
      riley = member_fixture(team, %{name: "Riley Okafor", has_photo: false})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{riley.id}/card")

      assert has_element?(lv, "#no-photo", "Riley Okafor has no photo. An ID card needs one.")

      assert has_element?(
               lv,
               ~s|#add-photo[href="#{add_photo_path(team, riley)}"]|,
               "Add a photo"
             )

      assert has_element?(lv, "#member-actions #member-change-photo", "Add a photo")

      refute has_element?(lv, "#issue")

      # A card out with the placeholder keeps its facts, and gets the button too.
      member_card_fixture(riley)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{riley.id}/card")
      assert has_element?(lv, "#card #add-photo", "Add a photo")
      refute has_element?(lv, "#no-photo")
    end

    test "a member with a photo gets Change photo in Actions, with the other changes",
         %{conn: conn, team: team, member: member} do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")

      assert has_element?(
               lv,
               ~s|#member-actions #member-change-photo[href="#{~p"/teams/#{team}/members/#{member.id}/photo"}"]|,
               "Change photo"
             )

      assert has_element?(lv, "#issue")
      refute has_element?(lv, "#add-photo")
    end

    test "a team with ID cards off still gets the line and the button", %{conn: conn, team: team} do
      team |> Ecto.Changeset.change(id_cards_enabled: false) |> Repo.update!()
      riley = member_fixture(team, %{name: "Riley Okafor", has_photo: false})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{riley.id}/card")

      assert has_element?(lv, "#id-cards-off")
      assert has_element?(lv, "#no-photo #add-photo")
      assert has_element?(lv, "#no-photo p", "Riley Okafor has no photo.")
      refute has_element?(lv, "#no-photo", "An ID card needs one.")
    end

    test "with ID cards off a photo that waits is checked with no card named", %{
      conn: conn,
      team: team
    } do
      team |> Ecto.Changeset.change(id_cards_enabled: false) |> Repo.update!()
      cam = member_fixture(team, %{name: "Cameron Ruiz", has_photo: true})
      member_photo_fixture(cam, %{inserted_at: ~U[2026-11-12 20:34:00.000000Z]})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{cam.id}/card")

      assert lv |> element("#photo-waiting-text") |> render() =~
               "Accept it and it becomes their photo in D4H."

      assert has_element?(lv, "#photo-compare figcaption", "Now")
      refute lv |> element("#photo-waiting") |> render() =~ "ID card"
    end
  end

  test "with Member photos off, the tab has no Add a photo, no ask, and no photo to check", %{
    conn: conn,
    team: team
  } do
    riley = member_fixture(team, %{name: "Riley Okafor", has_photo: false})
    member_photo_fixture(riley)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{riley.id}/card")

    assert has_element?(lv, "#issue")
    refute has_element?(lv, "#add-photo")
    refute has_element?(lv, "#ask-photo")
    refute has_element?(lv, "#photo-waiting")
    refute has_element?(lv, "#card-tab-count")
  end

  # The photo a member added (#1029) is checked where their card is: no page of its own.
  describe "a photo that waits (#1029)" do
    setup %{team: team} do
      team =
        team
        |> Ecto.Changeset.change(member_photos_enabled: true, d4h_access_key: "team-key")
        |> Repo.update!()

      cam = member_fixture(team, %{name: "Cameron Ruiz", has_photo: true})

      photo =
        member_photo_fixture(cam, %{
          turns: 1,
          x: 0.5,
          y: 0.4,
          side: 0.5,
          inserted_at: ~U[2026-11-12 20:34:00.000000Z]
        })

      %{team: team, cam: cam, photo: photo}
    end

    defp stub_documents do
      RecordsStub.stub(fn _method, _path, _body ->
        {200, %{"id" => 9, "targetResource" => %{"id" => 70}}}
      end)
    end

    test "every tab counts it on ID card, and the tab shows it beside the one on the card", %{
      conn: conn,
      team: team,
      cam: cam,
      member: member
    } do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{cam.id}")
      assert has_element?(lv, "#card-tab-count", "1 photo waiting")

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{cam.id}/card")
      assert has_element?(lv, "#card-tab-count")
      assert has_element?(lv, "#photo-waiting", "A new photo is waiting")

      image = ~p"/teams/#{team}/members/#{cam.id}/image"
      assert has_element?(lv, ~s|#photo-compare #photo-on-card[src^="#{image}"]|)
      waiting = ~p"/teams/#{team}/members/#{cam.id}/photo/waiting"
      assert has_element?(lv, ~s|#photo-compare #photo-new[src^="#{waiting}?shape=placed"]|)

      assert has_element?(
               lv,
               "#photo-waiting-text",
               "Cameron added it on Nov 12, 2026. Accept it and it becomes their photo in D4H, and on their ID card."
             )

      fix = ~p"/teams/#{team}/members/#{cam.id}/photo?#{[from: "card", waiting: 1]}"
      assert has_element?(lv, ~s|#photo-fix[href="#{fix}"]|, "Fix the framing")

      # A member with nothing waiting has neither.
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")
      refute has_element?(lv, "#card-tab-count")
      refute has_element?(lv, "#photo-waiting")
    end

    test "a member with no photo yet has nothing on the card to compare", %{
      conn: conn,
      team: team,
      cam: cam
    } do
      cam |> Ecto.Changeset.change(has_photo: false) |> Repo.update!()
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{cam.id}/card")

      assert has_element?(lv, "#photo-new")
      refute has_element?(lv, "#photo-on-card")
    end

    test "Accept photo sends it as the member placed it, and the banner and the count go", %{
      conn: conn,
      team: team,
      cam: cam,
      photo: photo,
      user: user
    } do
      stub_documents()
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{cam.id}/card")

      lv |> element("#photo-accept") |> render_click()

      assert has_element?(lv, "#flash-info", "Photo accepted.")
      refute has_element?(lv, "#photo-waiting")
      refute has_element?(lv, "#card-tab-count")
      assert_received {:records, "POST", "/documents", {:multipart, _body}}

      accepted = Repo.reload!(photo)
      assert accepted.status == :accepted
      assert accepted.decided_by_user_id == user.id
      assert Repo.reload!(cam).photo_changed_at
    end

    test "a cleaned-up photo has no Fix the framing, and Accept photo sends it whole", %{
      conn: conn,
      team: team
    } do
      stub_documents()
      jo = member_fixture(team, %{name: "Jo Park", has_photo: true})

      photo =
        member_photo_fixture(jo, %{
          clean_up: true,
          cleaned_width: 300,
          cleaned_height: 300,
          turns: 1,
          x: 0.3,
          y: 0.3,
          side: 0.5
        })

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{jo.id}/card")
      assert has_element?(lv, "#photo-accept")
      refute has_element?(lv, "#photo-fix")

      lv |> element("#photo-accept") |> render_click()

      assert has_element?(lv, "#flash-info", "Photo accepted.")
      assert_received {:records, "POST", "/documents", {:multipart, _body}}

      assert %{status: :accepted, clean_up: true, turns: 0, x: 0.5, y: 0.5, side: 1.0} =
               Repo.reload!(photo)
    end

    test "a photo whose member turned Clean up off keeps Fix the framing", %{
      conn: conn,
      team: team
    } do
      jo = member_fixture(team, %{name: "Jo Park", has_photo: true})
      member_photo_fixture(jo, %{clean_up: false, cleaned_width: 300, cleaned_height: 300})

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{jo.id}/card")
      assert has_element?(lv, "#photo-fix", "Fix the framing")
    end

    test "a refusal from the team's records keeps it waiting, and says why", %{
      conn: conn,
      team: team,
      cam: cam,
      photo: photo
    } do
      RecordsStub.stub(fn _method, _path, _body -> {403, %{"message" => "Forbidden"}} end)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{cam.id}/card")

      lv |> element("#photo-accept") |> render_click()

      assert has_element?(lv, "#flash-error")
      assert has_element?(lv, "#photo-waiting")
      assert Repo.reload!(photo).status == :waiting
    end

    test "a store that does not give the photo keeps it waiting, to try again", %{
      conn: conn,
      team: team,
      cam: cam,
      photo: photo
    } do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{cam.id}/card")
      App.FileStoreOff.turn_off()

      lv |> element("#photo-accept") |> render_click()

      assert has_element?(lv, "#flash-error", "SAR Duty could not read the photo. Try again.")
      assert has_element?(lv, "#photo-waiting")
      assert Repo.reload!(photo).status == :waiting
      refute_received {:records, _method, _path, _body}
    end

    test "Decline photo asks first, takes a message, and emails a link to add another", %{
      conn: conn,
      team: team,
      cam: cam,
      photo: photo,
      user: user
    } do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{cam.id}/card")
      refute has_element?(lv, "#decline-photo-dialog")

      lv |> element("#photo-decline") |> render_click()

      assert has_element?(
               lv,
               "#decline-photo-dialog[phx-hook=AskDialog]",
               "Decline Cameron Ruiz's photo?"
             )

      assert has_element?(
               lv,
               "#decline-photo-dialog",
               "Cameron gets an email with a link to add another. No login needed."
             )

      assert has_element?(lv, "#decline-photo-dialog label", "A message (optional)")

      # Cancel or Escape: AskDialog sends the cancel event, and the photo still waits.
      render_hook(lv, "close-decline", %{})
      refute has_element?(lv, "#decline-photo-dialog")
      assert Repo.reload!(photo).status == :waiting

      # Decline photo: AskDialog sends the confirm event with the dialog's field.
      lv |> element("#photo-decline") |> render_click()
      render_hook(lv, "decline", %{"message" => " Try by the hall's white wall. "})

      assert has_element?(lv, "#flash-info", "Photo declined.")
      refute has_element?(lv, "#decline-photo-dialog")
      refute has_element?(lv, "#photo-waiting")
      refute has_element?(lv, "#card-tab-count")

      declined = Repo.reload!(photo)
      assert declined.status == :declined
      assert declined.decline_message == "Try by the hall's white wall."
      assert declined.decided_by_user_id == user.id

      assert %PhotoAsk{declined: true, message: "Try by the hall's white wall."} =
               Repo.get_by!(PhotoAsk, member_id: cam.id)

      assert_email_sent(subject: "#{team.name} needs another photo for your ID card")
      assert has_element?(lv, "#photo-asked", "declined their photo on")
    end

    test "declining a retiring member's photo asks them for nothing, and the dialog says so",
         %{conn: conn, team: team, cam: cam, photo: photo} do
      leavers = group_fixture(team)
      team |> Ecto.Changeset.change(retiring_d4h_group_id: leavers.d4h_group_id) |> Repo.update!()
      group_member_fixture(leavers, cam)

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{cam.id}/card")
      lv |> element("#photo-decline") |> render_click()

      assert has_element?(
               lv,
               "#decline-photo-dialog",
               "Cameron is retiring, so is not asked for another."
             )

      render_hook(lv, "decline", %{"message" => ""})

      assert Repo.reload!(photo).status == :declined
      refute Repo.get_by(PhotoAsk, member_id: cam.id)
      assert_no_email_sent()
      refute has_element?(lv, "#photo-asked")
    end

    test "a message over 300 characters declines nothing", %{
      conn: conn,
      team: team,
      cam: cam,
      photo: photo
    } do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{cam.id}/card")
      lv |> element("#photo-decline") |> render_click()
      render_hook(lv, "decline", %{"message" => String.duplicate("a", 301)})

      assert has_element?(lv, "#flash-error", "Keep the message under 300 characters.")
      assert Repo.reload!(photo).status == :waiting
    end

    test "one decided in another tab says so, and the banner goes", %{
      conn: conn,
      team: team,
      cam: cam,
      photo: photo
    } do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{cam.id}/card")
      photo |> Ecto.Changeset.change(status: :declined) |> Repo.update!()

      lv |> element("#photo-accept") |> render_click()

      assert has_element?(lv, "#flash-error")
      refute has_element?(lv, "#photo-waiting")
      assert MemberPhoto |> Repo.all() |> Enum.map(& &1.status) == [:declined]
    end
  end

  # Ask for a photo (#1030) is a confirm on the tab: no page, and no message to write.
  describe "Ask for a photo (#1030)" do
    setup %{team: team} do
      team = team |> Ecto.Changeset.change(member_photos_enabled: true) |> Repo.update!()
      riley = member_fixture(team, %{name: "Riley Okafor", has_photo: false})
      %{team: team, riley: riley}
    end

    test "asks in a confirm, emails the link, and says who asked", %{
      conn: conn,
      team: team,
      riley: riley
    } do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{riley.id}/card")

      assert has_element?(
               lv,
               ~s|#no-photo #ask-photo[data-confirm="Ask Riley Okafor for a photo? Riley gets an email with a link to add one. No login needed."]|,
               "Ask for a photo"
             )

      refute has_element?(lv, "#ask-photo[data-confirm-check]")
      refute has_element?(lv, "#photo-asked")

      lv |> element("#ask-photo") |> render_click()

      assert has_element?(lv, "#flash-info", "Asked Riley Okafor for a photo.")

      assert %PhotoAsk{declined: false, message: nil} =
               Repo.get_by!(PhotoAsk, member_id: riley.id)

      assert_email_sent(subject: "#{team.name} needs a photo for your ID card")
      assert has_element?(lv, "#photo-asked", "asked for a photo on")

      # Asked in the last 7 days: asking again is an exception the confirm waits on.
      assert has_element?(
               lv,
               ~s|#ask-photo[data-confirm-check="I know members asked in the last 7 days should not be asked again. I'm making an exception."]|
             )

      assert has_element?(lv, ~s|#ask-photo[data-confirm-warning^="Riley Okafor was asked"]|)

      # The ask closes, as when they add one. Asking again this week is still an exception.
      PhotoAsk.close_for_member(riley, DateTime.utc_now())
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{riley.id}/card")

      refute has_element?(lv, "#photo-asked")
      assert has_element?(lv, "#ask-photo[data-confirm-check]")
      assert has_element?(lv, ~s|#ask-photo[data-confirm-warning^="Riley Okafor was asked"]|)
    end

    test "a member with a photo is asked for a new one, beside Issue ID card", %{
      conn: conn,
      team: team,
      member: member
    } do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")
      assert has_element?(lv, "#issue")
      assert has_element?(lv, "#ask-photo", "Ask for a photo")
    end

    test "a member with no email cannot be asked, and the tab says why", %{conn: conn, team: team} do
      eli = member_fixture(team, %{name: "Eli Haddad", email: nil, has_photo: false})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{eli.id}/card")

      assert has_element?(lv, "#ask-photo[disabled]")
      assert has_element?(lv, "#ask-photo-why", "Eli Haddad has no email, so cannot be asked.")
    end

    test "nobody asks a member who is retired, or not a person", %{conn: conn, team: team} do
      old = member_fixture(team, %{name: "Old Timer", left_at: ~U[2020-01-01 00:00:00Z]})
      truck = member_fixture(team, %{name: "Truck 1", not_a_person: true})

      for member <- [old, truck] do
        {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")
        refute has_element?(lv, "#ask-photo")
        refute has_element?(lv, "#ask-photo-why")
      end
    end

    test "asked by someone else since the tab opened: nobody is asked, and the confirm now waits",
         %{conn: conn, team: team, riley: riley} do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{riley.id}/card")
      refute has_element?(lv, "#ask-photo[data-confirm-check]")

      other = App.AccountsFixtures.user_fixture()
      {:ok, [_ask]} = AskForPhoto.call(team, other, [riley.id], [], DateTime.utc_now())
      assert_email_sent()

      lv |> element("#ask-photo") |> render_click()

      assert has_element?(
               lv,
               "#flash-error",
               "Riley Okafor was asked since this page opened, so nobody was asked. Ask again to make an exception."
             )

      assert_no_email_sent()
      assert has_element?(lv, "#ask-photo[data-confirm-check]")

      lv |> element("#ask-photo") |> render_click()
      assert has_element?(lv, "#flash-info", "Asked Riley Okafor for a photo.")
      assert_email_sent()
    end

    test "an email that did not send says so", %{conn: conn, team: team, riley: riley, user: user} do
      {:ok, [ask]} = AskForPhoto.call(team, user, [riley.id], [], DateTime.utc_now())
      PhotoAsk.set_email_status!(ask, :failed)

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{riley.id}/card")
      assert has_element?(lv, "#photo-ask-failed", "The email did not send. Ask again.")
    end
  end

  # A lost phone: Cancel, then Issue, which the tab shows next.
  test "a lost phone: Cancel ID card, then Issue ID card makes a new code and emails it",
       %{conn: conn, team: team, member: member} do
    old = member_card_fixture(member)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")
    refute has_element?(lv, "#cancel-card-hint")
    button = element(lv, "#cancel-card")
    assert render(button) =~ "To give them a new one, select Issue ID card."

    render_click(button)
    lv |> element("#issue") |> render_click()

    assert Repo.reload!(old).revoked_at
    card = MemberCard.find_current(team, member)
    assert card.code != old.code
    assert has_element?(lv, "#card-code", MemberCard.format_code(card.code))
    assert_email_sent(&(emailed_card_id(&1) == card.id))
  end

  # The switch's name means little this far from it, so the confirm says what it does.
  test "with Every member gets a card on, the confirm says they get a new one",
       %{conn: conn, team: team, member: member} do
    team |> Ecto.Changeset.change(every_member_card: true) |> Repo.update!()
    member_card_fixture(member)
    no_photo = member_fixture(team, %{has_photo: false})
    member_card_fixture(no_photo)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")

    assert render(element(lv, "#cancel-card")) =~
             "Your team gives every current member an ID card, so they get a new one at the next refresh."

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{no_photo.id}/card")
    assert render(element(lv, "#cancel-card")) =~ "so they get a new one after a photo is added."
  end

  test "shows the card as the member sees it", %{conn: conn, team: team, member: member} do
    member_card_fixture(member)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")

    assert has_element?(lv, ~s{#card-image[src^="/cards/"][src*="/image?v="]})
  end

  test "a member's first card gets their Wallet serial, and cards made before keep theirs",
       %{team: team, member: member} do
    {:ok, first} = IssueMemberCard.call(team, member, DateTime.utc_now())
    assert first.serial_number == "member-#{member.id}"

    other = member_fixture(team)
    member_card_fixture(other, %{serial_number: "member-card-5"})
    {:ok, replacement} = IssueMemberCard.call(team, other, DateTime.utc_now())
    assert replacement.serial_number == "member-card-5"
  end

  test "issues a card and emails it", %{conn: conn, team: team, member: member} do
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")
    assert has_element?(lv, "#no-card")

    lv |> element("#issue") |> render_click()

    card = MemberCard.find_current(team, member)
    assert has_element?(lv, "#card-code", MemberCard.format_code(card.code))

    url = "#{Web.VerifyHost.url()}/#{MemberCard.format_code(card.code)}"
    assert has_element?(lv, ~s(#card-verify-link[href="#{url}"]))

    assert_email_sent(&(emailed_card_id(&1) == card.id))
    assert has_element?(lv, "#card-emailed", "to #{member.email}")
  end

  test "says when the card's email did not send", %{conn: conn, team: team, member: member} do
    member_card_fixture(member, %{email_status: :failed})
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")

    assert has_element?(lv, "#card-emailed", "Did not send")
  end

  test "a retired member gets no card, and an old one shows not active",
       %{conn: conn, team: team} do
    member = member_fixture(team, %{left_at: ~U[2026-01-01 00:00:00Z]})
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")

    assert has_element?(lv, "#no-card", "is retired")
    refute has_element?(lv, "#issue")
    render_click(lv, "issue", %{})
    assert MemberCard.find_current(team, member) == nil

    member_card_fixture(member)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")
    assert has_element?(lv, "#card-status", "Not active")
    assert has_element?(lv, "#cancel-card")
    refute has_element?(lv, "#email-pass")
  end

  test "a retiring member gets no card, and an old one shows not active (#893)",
       %{conn: conn, team: team, member: member} do
    leavers = group_fixture(team)
    team |> Ecto.Changeset.change(retiring_d4h_group_id: leavers.d4h_group_id) |> Repo.update!()
    group_member_fixture(leavers, member)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")
    assert has_element?(lv, "#no-card", "is retiring")
    refute has_element?(lv, "#issue")

    member_card_fixture(member)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")
    assert has_element?(lv, "#card-status", "Not active: #{member.name} is retiring")
    refute has_element?(lv, "#refresh-card")
  end

  describe "Cancel ID card (#964)" do
    setup %{team: team, member: member} do
      leavers = group_fixture(team)

      team =
        team
        |> Ecto.Changeset.change(retiring_d4h_group_id: leavers.d4h_group_id)
        |> Repo.update!()

      %{team: team, leavers: leavers, member: member}
    end

    test "cancels a retiring member's card, says when, and history says who",
         %{conn: conn, user: user, team: team, leavers: leavers, member: member} do
      group_member_fixture(leavers, member)
      card = member_card_fixture(member)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")

      assert has_element?(lv, "#cancel-card-hint", "Cancel it if they should not have it at all")
      button = element(lv, "#cancel-card")
      assert render(button) =~ "Cancel #{member.name}&#39;s ID card?"
      assert render(button) =~ "If they come back, select Issue ID card to give them a new one."

      render_click(button)

      assert Repo.reload!(card).revoked_at
      assert MemberCard.find_current(team, member) == nil
      assert has_element?(lv, "#no-card", "is retiring, so they cannot get an ID card")
      assert has_element?(lv, "#card-cancelled", "Their last one was cancelled on")
      refute has_element?(lv, "#issue")

      assert [entry] =
               team |> ChangeHistory.for_member(member) |> Enum.filter(&(&1.kind == :standing))

      assert entry.text == "ID card cancelled"
      assert entry.applied_by == user.email
    end

    test "a cancelled card isn't remade while they're retired, and is when they come back",
         %{conn: conn, team: team, member: member} do
      team = team |> Ecto.Changeset.change(every_member_card: true) |> Repo.update!()
      retired = member_fixture(team, %{left_at: ~U[2026-01-01 00:00:00Z]})
      member_card_fixture(retired)
      # Everyone active has a card.
      IssueEveryMemberCard.call(team, DateTime.utc_now())
      assert MemberCard.find_current(team, member)

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{retired.id}/card")
      button = element(lv, "#cancel-card")
      assert render(button) =~ "so they get a new one if they come back."

      render_click(button)
      assert IssueEveryMemberCard.call(team, DateTime.utc_now()) == 0
      assert MemberCard.find_current(team, retired) == nil

      retired |> Ecto.Changeset.change(left_at: nil) |> Repo.update!()
      assert IssueEveryMemberCard.call(team, DateTime.utc_now()) == 1
      assert MemberCard.find_current(team, retired)
    end
  end

  test "endorsements: a link to pick them until the team shows some, then the member's",
       %{conn: conn, team: team, member: member} do
    member_card_fixture(member)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")
    assert has_element?(lv, "#card-qualifications a", "Select endorsements to show")

    endorsement_fixture(team, %{on_card: true})
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")
    assert has_element?(lv, "#card-qualifications", "None")
    refute has_element?(lv, "#card-qualifications a")
  end

  test "a team without ID cards sees why, and no way to issue one", %{
    conn: conn,
    team: team,
    member: member
  } do
    team |> Ecto.Changeset.change(id_cards_enabled: false) |> Repo.update!()
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")

    assert has_element?(lv, "#id-cards-off")
    refute has_element?(lv, "#issue")
    render_click(lv, "issue", %{})
    assert MemberCard.find_current(team, member) == nil
  end

  # A pass goes on the member's phone, from Your membership, never the team admin's.
  test "offers no Wallet buttons", %{conn: conn, team: team, member: member} do
    App.ApplePassCredentials.configure()
    App.GoogleWalletCredentials.configure()
    member_card_fixture(member)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")

    assert has_element?(lv, "#email-pass")
    refute has_element?(lv, "#apple-pass")
    refute has_element?(lv, "#google-pass")
  end

  describe "with Apple Wallet set up" do
    setup do
      App.ApplePassCredentials.configure()
      Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 200, png_fixture(640, 480)))
      :ok
    end

    test "emails the card's link to the member", %{conn: conn, team: team, member: member} do
      card = member_card_fixture(member)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")

      lv |> element("#email-pass") |> render_click()

      assert_email_sent(fn email ->
        assert email.to == [{member.name, member.email}]
        assert emailed_card_id(email) == card.id
        assert email.attachments == []
      end)

      assert render(lv) =~ "Sending the ID card to #{member.email}"
      assert has_element?(lv, "#card-emailed", "to #{member.email}")
    end

    # Their card is live until someone cancels it (#1012).
    test "a card holder with no photo still gets Email and Refresh, beside Cancel",
         %{conn: conn, team: team} do
      member = member_fixture(team, %{has_photo: false})
      member_card_fixture(member)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")

      assert has_element?(lv, "#email-pass")
      assert has_element?(lv, "#refresh-card")
      assert has_element?(lv, "#cancel-card")
      refute has_element?(lv, "#replace")
    end

    test "offers no email button when D4H has no email", %{conn: conn, team: team} do
      member = member_fixture(team, %{email: nil})
      member_card_fixture(member)

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")

      refute has_element?(lv, "#email-pass")
      assert has_element?(lv, "#card-delivery", "has no email. Add one in D4H")
    end

    test "says how the card reaches the member", %{conn: conn, team: team, member: member} do
      member_card_fixture(member)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")
      assert has_element?(lv, "#card-delivery", "Email it so #{member.name} can add it")

      team |> Ecto.Changeset.change(member_logins: true) |> Repo.update!()
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")
      assert has_element?(lv, "#card-delivery", "adds it to Wallet from Your membership")

      member |> Ecto.Changeset.change(d4h_permission: 4) |> Repo.update!()
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")
      assert has_element?(lv, "#card-delivery", "Email it so #{member.name} can add it")
    end
  end

  describe "a card's phones" do
    setup %{member: member} do
      App.ApplePassCredentials.configure()
      Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 404, ""))
      %{card: member_card_fixture(member, %{authentication_token: "token-0123456789abcdef"})}
    end

    test "a card in no Wallet says so", %{
      conn: conn,
      team: team,
      member: member
    } do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")

      assert has_element?(lv, "#card-phones", "Not in Wallet yet")
    end

    test "shows the phones, and ticks over when a phone fetches",
         %{conn: conn, team: team, member: member, card: card} do
      PassRegistration.register!(card, "device-1", "push-token-1")
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")
      assert has_element?(lv, "#card-phones", "In Apple Wallet on 1 device")

      PassRegistration.register!(card, "device-2", "push-token-2")
      MemberCard.record_pass_fetched!(card, ~U[2026-09-30 22:42:00.000000Z])

      assert has_element?(lv, "#card-phones", "In Apple Wallet on 2 devices")
      # Google Wallet has nothing like it (#1012).
      refute render(lv) =~ "last downloaded"
    end

    test "Refresh ID card tells the phones to download it again, with no email",
         %{conn: conn, team: team, member: member, card: card} do
      test_pid = self()
      PassRegistration.register!(card, "device-1", "push-token-1")

      Req.Test.stub(App.Adapter.APNs, fn conn ->
        send(test_pid, {:pushed, conn.request_path})
        Plug.Conn.send_resp(conn, 200, "")
      end)

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")
      lv |> element("#refresh-card[phx-disable-with]") |> render_click()

      assert_received {:pushed, "/3/device/push-token-1"}
      assert Repo.reload!(card).pass_updated_at != card.pass_updated_at
      refute Repo.reload!(member).has_photo

      assert has_element?(lv, "#flash-info", "#{member.name}'s ID card refreshed.")
      assert has_element?(lv, "#flash-info", "Phones that hold it get it within a minute.")

      assert_no_email_sent()
    end
  end

  describe "with Google Wallet set up" do
    setup do
      App.GoogleWalletCredentials.configure()
      App.GoogleWalletCredentials.stub(self())
      :ok
    end

    test "says when the card is in Google Wallet", %{conn: conn, team: team, member: member} do
      card = member_card_fixture(member)
      MemberCard.mark_in_wallet!(card, DateTime.utc_now())
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/card")

      assert has_element?(lv, "#card-phones", "In Google Wallet")
    end
  end
end
