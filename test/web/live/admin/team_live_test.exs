defmodule Web.Admin.TeamLiveTest do
  use Web.ConnCase

  import App.AccountsFixtures
  import App.DataFixtures
  import Ecto.Query, only: [where: 2]
  import Phoenix.LiveViewTest

  alias App.Adapter.D4H
  alias App.Model.Event
  alias App.Model.Team
  alias App.Model.TeamLoginGrant
  alias App.RecordsStub
  alias App.Repo

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture(%{team: %{name: "Coast Range SAR"}})
    admin = make_admin(user)
    %{conn: log_in_user(conn, admin), admin: admin, team: team}
  end

  test "shows the team's facts, and its organization", %{conn: conn, team: team} do
    organization_fixture([team], %{name: "Western SAR Association", slug: "wsara"})
    {:ok, lv, _html} = live(conn, ~p"/admin/teams/#{team.id}")

    assert has_element?(lv, "#team-facts", team.subdomain)
    assert has_element?(lv, ~s|#team-organization a[href="/orgs/wsara/teams/#{team.subdomain}"]|)
    assert has_element?(lv, "#open-team")
  end

  test "lists team admins once per email, with D4H access and login grants",
       %{conn: conn, team: team} do
    manager_fixture(team, %{email: "Owner@example.com"})
    TeamLoginGrant.grant!(team, "owner@example.com", "Treasurer")
    TeamLoginGrant.grant!(team, "office@example.com", nil)

    {:ok, lv, _html} = live(conn, ~p"/admin/teams/#{team.id}")

    assert has_element?(lv, "#team-admin-owner\\@example\\.com", "D4H Owner")
    assert has_element?(lv, "#team-admin-owner\\@example\\.com", "Login grant: Treasurer")
    assert has_element?(lv, "#team-admin-office\\@example\\.com", "Never")
  end

  # Oban runs inline in tests, so the refresh runs; with no key it fails at once.
  test "Refresh refreshes the team", %{conn: conn, team: team} do
    {:ok, lv, _html} = live(conn, ~p"/admin/teams/#{team.id}")

    lv |> element("#refresh-team") |> render_click()
    assert Repo.reload!(team).d4h_refresh_result =~ "Error"
  end

  test "turns ID cards off", %{conn: conn, team: team} do
    {:ok, lv, _html} = live(conn, ~p"/admin/teams/#{team.id}")

    lv |> element("#id-cards-off") |> render_click()
    refute Repo.reload!(team).id_cards_enabled
    assert has_element?(lv, "#team-id-cards-state", "Off")
  end

  test "Turn off and Turn on ID cards say who gets the email, and email them (#1128)",
       %{conn: conn, admin: admin, team: team} do
    manager_fixture(team, %{name: "Alex Chen", email: "alex@example.com"})
    user_fixture(%{email: "alex@example.com", last_seen_at: ~U[2026-11-01 12:00:00Z]})
    App.Model.Member |> where(email: ^admin.email) |> Repo.update_all(set: [name: "Zoe Admin"])
    {:ok, lv, _html} = live(conn, ~p"/admin/teams/#{team.id}")

    assert confirm(lv, "#id-cards-off") ==
             "Turn off ID cards for Coast Range SAR? This cancels its 0 ID cards. Emails Alex Chen and Zoe Admin, its team admins who use SAR Duty."

    lv |> element("#id-cards-off") |> render_click()
    assert_received {:email, %{to: [{"", "alex@example.com"}], subject: "ID cards are off" <> _}}
    assert_received {:email, %{to: [{"", email}], subject: "ID cards are off" <> _}}
    assert email == admin.email
    refute_received {:email, _email}

    assert confirm(lv, "#id-cards-on") ==
             "Turn on ID cards for Coast Range SAR? Members add their card from Your membership. Emails Alex Chen and Zoe Admin, its team admins who use SAR Duty."
  end

  defp confirm(lv, selector) do
    [text] =
      lv
      |> element(selector)
      |> render()
      |> Floki.parse_fragment!()
      |> Floki.attribute("data-confirm")

    text
  end

  test "a SAR Duty admin turns team forms on and off, and sees how many the team has (#1083)",
       %{conn: conn, team: team} do
    form_fixture(team, %{name: "Debrief"})
    {:ok, lv, _html} = live(conn, ~p"/admin/teams/#{team.id}")
    assert has_element?(lv, "#team-forms-state", "Off · 1 form")

    lv |> element("#team-forms-on") |> render_click()
    assert Repo.reload!(team).forms_enabled
    assert has_element?(lv, "#team-forms-state", "On")

    lv |> element("#team-forms-off") |> render_click()
    refute Repo.reload!(team).forms_enabled
    assert has_element?(lv, "#team-forms-state", "Off")
  end

  describe "login grants" do
    test "a SAR Duty admin adds one, stored lowercase, with an event naming who acted",
         %{conn: conn, admin: admin, team: team} do
      {:ok, lv, _html} = live(conn, ~p"/admin/teams/#{team.id}")

      lv
      |> form("#grant-form", grant: %{email: " Office@Example.com ", reason: "Shared inbox"})
      |> render_submit()

      assert [grant] = TeamLoginGrant.get_for_team(team)
      assert grant.email == "office@example.com"
      assert grant.added_by_user_id == admin.id
      assert has_element?(lv, "#team-admin-office\\@example\\.com", "Added by #{admin.email}")

      event = Event.get_last(:login_grant_added)
      assert event.user_id == admin.id
      assert event.team_id == team.id
      assert event.who == Event.who("office@example.com")
    end

    test "a bad or repeated email is a field error", %{conn: conn, team: team} do
      TeamLoginGrant.grant!(team, "office@example.com", nil)
      {:ok, lv, _html} = live(conn, ~p"/admin/teams/#{team.id}")

      html = lv |> form("#grant-form", grant: %{email: "office"}) |> render_submit()
      assert html =~ "Enter an email like name@example.com."

      html = lv |> form("#grant-form", grant: %{email: "OFFICE@example.com"}) |> render_submit()
      assert html =~ "This email has a login grant already."
      assert length(TeamLoginGrant.get_for_team(team)) == 1
    end

    test "Remove takes away only the grant from an email that is also a D4H Owner",
         %{conn: conn, admin: admin, team: team} do
      manager_fixture(team, %{email: "owner@example.com"})
      grant = TeamLoginGrant.grant!(team, "owner@example.com", "Treasurer")
      {:ok, lv, _html} = live(conn, ~p"/admin/teams/#{team.id}")

      lv |> element("#remove-grant-#{grant.id}") |> render_click()

      assert TeamLoginGrant.get_for_team(team) == []
      assert has_element?(lv, "#team-admin-owner\\@example\\.com", "D4H Owner")
      assert Event.get_last(:login_grant_removed).user_id == admin.id
    end

    test "removing is scoped to the team", %{conn: conn, team: team} do
      other = team_fixture()
      grant = TeamLoginGrant.grant!(other, "office@example.com", nil)
      {:ok, lv, _html} = live(conn, ~p"/admin/teams/#{team.id}")

      assert render_click(lv, "remove_grant", %{id: grant.id}) =~ "removed already"
      assert [_grant] = TeamLoginGrant.get_for_team(other)
    end
  end

  test "is a 404 for team admins and organization admins", %{conn: conn, team: team} do
    %{user: team_admin} = user_with_team_fixture()
    org_admin = user_fixture()
    organization_admin_fixture(organization_fixture([team]), org_admin.email)

    for user <- [team_admin, org_admin] do
      assert_error_sent 404, fn ->
        conn |> log_in_user(user) |> get(~p"/admin/teams/#{team.id}")
      end
    end
  end

  test "an unknown id is a 404", %{conn: conn} do
    assert_error_sent 404, fn -> get(conn, "/admin/teams/999999") end
    assert_error_sent 404, fn -> get(conn, "/admin/teams/abc") end
  end

  describe "Delete team" do
    test "stays off until the name is typed, then deletes the team",
         %{conn: conn, team: team} do
      {:ok, lv, _html} = live(conn, ~p"/admin/teams/#{team.id}")
      assert has_element?(lv, "#delete-form button[disabled]")

      lv |> form("#delete-form", delete: %{name: "Coast Range"}) |> render_change()
      assert has_element?(lv, "#delete-form button[disabled]")

      lv |> form("#delete-form", delete: %{name: "coast range sar"}) |> render_change()
      refute has_element?(lv, "#delete-form button[disabled]")

      lv |> form("#delete-form", delete: %{name: "coast range sar"}) |> render_submit()
      assert_redirect(lv, ~p"/admin")
      refute Repo.get(Team, team.id)
    end

    test "a team on SAR Duty Records says it goes there too, and a refusal keeps it",
         %{conn: conn} do
      team = team_fixture(%{name: "Fjord SAR", d4h_api_host: D4H.records_host()})
      RecordsStub.stub(fn "DELETE", _path, _body -> {500, %{"title" => "Down"}} end)

      {:ok, lv, html} = live(conn, ~p"/admin/teams/#{team.id}")
      assert html =~ "Its SAR Duty Records team is switched off now and goes in 7 days."

      lv |> form("#delete-form", delete: %{name: "Fjord SAR"}) |> render_submit()
      assert render(lv) =~ "SAR Duty Records refused, so nothing was deleted"
      assert Repo.get(Team, team.id)
    end
  end
end
