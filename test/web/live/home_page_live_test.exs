defmodule Web.HomePageLiveTest do
  use Web.ConnCase

  import App.AccountsFixtures
  import Phoenix.LiveViewTest

  test "a visitor sees what SAR Duty is for, and sign up and log in", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/")

    assert has_element?(lv, "#home-title")
    assert has_element?(lv, ~s(#start-top a[href="/signup"]))
    assert has_element?(lv, ~s(#start-top a[href="/login"]))
    assert has_element?(lv, ~s(#start-end a[href="/signup"]))
  end

  test "the page lists what SAR Duty does and how to get involved", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/")

    assert has_element?(lv, "#home-more h3", "Equipment")
    assert has_element?(lv, ~s(#home-coming a[href="mailto:support@sarduty.com"]))
    assert has_element?(lv, ~s(#home-coming a[href="https://github.com/gshaw/sarduty"]))
  end

  test "the page links to where a tax credit letter is verified", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/")

    assert has_element?(lv, ~s(a[href="#{Web.VerifyHost.url()}"]))
  end

  # The pictures are the app's own screens, with its buttons and links in them.
  test "each picture has a name, and nothing in it takes focus", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/")

    for id <- ~w(home-dashboard home-letter home-id-card home-door home-check home-report) do
      assert has_element?(lv, "##{id}[role=img][aria-label] > [inert]")
    end

    refute has_element?(lv, ".home-picture :is(a[href], button, input):not([inert] *)")
  end

  test "a logged-in user with no team is told where access comes from", %{conn: conn} do
    {:ok, lv, _html} = conn |> log_in_user(user_fixture()) |> live(~p"/")

    assert has_element?(lv, "#start-top", "You are not on a team yet")
    assert has_element?(lv, ~s(#start-top a[href="/signup"]))
    refute has_element?(lv, ~s(#start-top a[href="/login"]))
  end

  test "a logged-in user sees their teams, and the rest of the page", %{conn: conn} do
    user = user_fixture()
    team = App.DataFixtures.team_fixture()
    _member = App.DataFixtures.member_fixture(team, %{email: user.email, d4h_permission: 0})
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/")

    assert has_element?(lv, "#start-top", "Your team")
    refute has_element?(lv, "#start-top", "Your teams")
    assert has_element?(lv, ~s(#start-top a[href="/teams/#{team.subdomain}"]))
    refute has_element?(lv, "#start-end")
    assert has_element?(lv, "#home-title")
  end

  test "several teams each get a row of their own", %{conn: conn} do
    user = user_fixture()

    teams =
      for _n <- 1..3 do
        team = App.DataFixtures.team_fixture()
        App.DataFixtures.member_fixture(team, %{email: user.email, d4h_permission: 0})
        team
      end

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/")

    assert has_element?(lv, "#start-top", "Your teams")

    for team <- teams do
      assert has_element?(lv, ~s(#start-top .home-teams li a[href="/teams/#{team.subdomain}"]))
    end
  end

  test "a member who manages no team opens their membership", %{conn: conn} do
    %{team: team, user: user} = App.DataFixtures.member_with_login_fixture()
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/")

    assert has_element?(lv, "#start-top", "Your membership")
    assert has_element?(lv, ~s(#start-top a[href="/teams/#{team.subdomain}/me"]))
    refute has_element?(lv, "#start-end")
  end

  # Their email alone logs them in, with no team to match (#512).
  test "an organization admin on no team opens their organization", %{conn: conn} do
    user = user_fixture()
    organization = App.DataFixtures.organization_fixture()
    App.DataFixtures.organization_admin_fixture(organization, user.email)
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/")

    assert has_element?(lv, "#start-top", "Your organization")
    assert has_element?(lv, ~s(#start-top a[href="/orgs/#{organization.slug}"]))
  end

  test "the footer links to the home, terms and privacy pages", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/")

    assert has_element?(lv, ~s(#footer-home[href="/"]))
    assert has_element?(lv, ~s(#footer-terms[href="/terms"]))
    assert has_element?(lv, ~s(#footer-privacy[href="/privacy"]))
  end

  test "the footer links to the verify site", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/")

    assert has_element?(lv, ~s(#footer-verify[href="#{Web.VerifyHost.url()}"]))
  end

  test "the home page links to the code on GitHub", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/")

    assert has_element?(lv, ~s(#home-github[href="https://github.com/gshaw/sarduty"]))
  end
end
