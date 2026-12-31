defmodule App.Operation.SetTeamIdCardsTest do
  use App.DataCase

  import App.AccountsFixtures
  import App.DataFixtures

  alias App.Mailer.TeamAdminMailer
  alias App.Model.Event
  alias App.Model.MemberCard
  alias App.Operation.IssueEveryMemberCard
  alias App.Operation.IssueMemberCard
  alias App.Operation.SetTeamIdCards
  alias App.Repo

  setup do
    %{admin: user_fixture(%{is_admin: true})}
  end

  test "a team with ID cards off can't issue one, and on it can", %{admin: admin} do
    team = team_fixture(%{id_cards_enabled: false})
    member = member_fixture(team)
    now = DateTime.utc_now()

    assert IssueMemberCard.call(team, member, now) == {:error, :id_cards_off}
    assert MemberCard.find_current(team, member) == nil

    {:ok, team} = SetTeamIdCards.call(team, true, admin, [])
    assert {:ok, %MemberCard{}} = IssueMemberCard.call(team, member, now)
    assert Event.get_last(:id_cards_turned_on).team_id == team.id
  end

  # So `has_photo` is current when pages start reading the photo copies (#110).
  test "turning ID cards on checks who has a photo before it saves", %{admin: admin} do
    team = team_fixture(%{id_cards_enabled: false, d4h_access_key: "team-key"})
    member = member_fixture(team)
    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      send(test, {:listed, Repo.reload!(team).id_cards_enabled})
      Req.Test.json(conn, %{"results" => [], "totalSize" => 0})
    end)

    {:ok, _team} = SetTeamIdCards.call(team, true, admin, [])

    assert_received {:listed, false}
    refute Repo.reload!(member).has_photo
  end

  test "turning ID cards on checks with Member photos already on too", %{admin: admin} do
    team =
      team_fixture(%{id_cards_enabled: false, member_photos_enabled: true, d4h_access_key: "k"})

    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      send(test, :listed)
      Req.Test.json(conn, %{"results" => [], "totalSize" => 0})
    end)

    {:ok, _team} = SetTeamIdCards.call(team, true, admin, [])

    assert_received :listed
  end

  test "a photo check that fails doesn't stop ID cards turning on", %{admin: admin} do
    team = team_fixture(%{id_cards_enabled: false, d4h_access_key: "team-key"})
    Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 500, ""))

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:ok, %{id_cards_enabled: true}} = SetTeamIdCards.call(team, true, admin, [])
      end)

    assert log =~ "list failed"
    assert Repo.reload!(team).id_cards_enabled
  end

  test "turning ID cards off cancels the team's cards, and no other team's", %{admin: admin} do
    team = team_fixture(%{every_member_card: true})
    card = team |> member_fixture() |> member_card_fixture()
    other = team_fixture() |> member_fixture() |> member_card_fixture()

    {:ok, team} = SetTeamIdCards.call(team, false, admin, [])

    refute team.id_cards_enabled
    # Every member gets a card goes off with it, and stays off when ID cards come back.
    refute team.every_member_card
    assert Repo.reload!(card).revoked_at
    refute Repo.reload!(other).revoked_at
    assert Event.get_last(:id_cards_turned_off).data["revoked"] == 1

    {:ok, team} = SetTeamIdCards.call(team, true, admin, [])
    refute team.every_member_card
  end

  test "a Features page opened before ID cards went off can't turn on every member's card",
       %{admin: admin} do
    page_team = team_fixture(%{id_cards_enabled: true})
    member = member_fixture(page_team)
    {:ok, _team} = SetTeamIdCards.call(page_team, false, admin, [])

    assert IssueEveryMemberCard.set(page_team, true, admin, DateTime.utc_now()) ==
             {:error, :id_cards_off}

    refute Repo.reload!(page_team).every_member_card
    assert MemberCard.find_current(page_team, member) == nil
  end

  test "a SAR Duty admin or the team's organization admins may; anyone else is refused" do
    team = team_fixture(%{id_cards_enabled: false})
    organization = organization_fixture([team])
    dana = user_fixture()
    organization_admin_fixture(organization, dana.email)
    stranger = user_fixture()
    other_admin = user_fixture()
    organization_admin_fixture(organization_fixture(), other_admin.email)
    team = Repo.reload!(team)

    assert SetTeamIdCards.call(team, true, stranger, []) == {:error, :forbidden}
    assert SetTeamIdCards.call(team, true, other_admin, []) == {:error, :forbidden}
    assert {:ok, %{id_cards_enabled: true}} = SetTeamIdCards.call(team, true, dana, [])
    assert Event.get_last(:id_cards_turned_on).user_id == dana.id
  end

  test "a team taken out of the organization is refused, even from a page loaded before" do
    team = team_fixture(%{id_cards_enabled: true})
    organization = organization_fixture([team])
    dana = user_fixture()
    organization_admin_fixture(organization, dana.email)
    loaded = Repo.reload!(team)

    loaded |> Ecto.Changeset.change(organization_id: nil) |> Repo.update!()

    assert SetTeamIdCards.call(loaded, false, dana, []) == {:error, :forbidden}
    assert Repo.reload!(team).id_cards_enabled
  end

  test "each change emails the confirmed team admins who use SAR Duty, naming who acted",
       %{admin: admin} do
    team = team_fixture(%{name: "Coast Range SAR"})
    manager_fixture(team, %{email: "owner@example.com"})
    user_fixture(%{email: "owner@example.com", last_seen_at: ~U[2026-11-01 12:00:00Z]})
    manager_fixture(team, %{email: "never@example.com"})
    team |> member_fixture() |> member_card_fixture()
    emails = team |> TeamAdminMailer.recipients(DateTime.utc_now()) |> Enum.map(& &1.email)
    assert emails == ["owner@example.com"]

    {:ok, team} = SetTeamIdCards.call(team, false, admin, emails)

    assert_received {:email, %{to: [{"", "owner@example.com"}]} = email}
    assert email.subject == "ID cards are off for Coast Range SAR"
    assert email.reply_to == {"", "support@sarduty.com"}
    assert email.text_body =~ "#{admin.email} turned off ID cards for Coast Range SAR"
    assert email.text_body =~ "Its 1 card is cancelled."
    refute_received {:email, _email}

    {:ok, _team} = SetTeamIdCards.call(team, true, admin, emails)

    assert_received {:email,
                     %{
                       to: [{"", "owner@example.com"}],
                       subject: "ID cards are on for Coast Range SAR"
                     }}

    refute_received {:email, _email}
  end

  test "with nobody to email, turning on and off still happens", %{admin: admin} do
    team = team_fixture(%{id_cards_enabled: false})
    manager_fixture(team, %{email: "never@example.com"})

    assert {:ok, team} = SetTeamIdCards.call(team, true, admin, [])
    assert team.id_cards_enabled
    assert {:ok, team} = SetTeamIdCards.call(team, false, admin, [])
    refute team.id_cards_enabled
    refute_received {:email, _email}
  end
end
