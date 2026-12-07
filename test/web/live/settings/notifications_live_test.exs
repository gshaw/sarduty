defmodule Web.Settings.NotificationsLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Operation.SaveTeamNotification

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    %{conn: log_in_user(conn, user), team: team}
  end

  defp open(conn, team), do: live(conn, ~p"/teams/#{team}/settings/notifications")

  test "the tab follows Admins, with Get help only while chores and certificates are off",
       %{conn: conn, team: team} do
    {:ok, lv, _html} = open(conn, team)

    assert has_element?(lv, ~s{nav a[href="/teams/#{team.subdomain}/settings/notifications"]})
    html = render(lv)
    {admins, _} = :binary.match(html, "/settings/admins\"")
    {notifications, _} = :binary.match(html, "/settings/notifications\"")
    {features, _} = :binary.match(html, "/settings/features\"")
    assert admins < notifications and notifications < features

    assert has_element?(lv, "#notification-get-help-link", "Get help messages")
    refute has_element?(lv, "#notification-certificates")
    refute has_element?(lv, "#notification-chores")
  end

  test "Certificates and Chores show with their feature on, in order", %{conn: conn} do
    %{team: team, user: user} = member_with_login_fixture()
    manager_fixture(team, %{email: user.email})
    {:ok, lv, _html} = conn |> log_in_user(user) |> open(team)

    assert has_element?(lv, "#notification-certificates", "One email each morning.")
    assert has_element?(lv, "#notification-chores", "A member logs a chore to accept.")

    ids =
      lv
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#notifications tr[id]")
      |> LazyHTML.attribute("id")

    assert ids == ["notification-get-help", "notification-certificates", "notification-chores"]
  end

  test "Safety reports shows with its feature on, on Every team admin with nothing saved",
       %{conn: conn, team: team} do
    team |> Ecto.Changeset.change(safety_reports_enabled: true) |> App.Repo.update!()
    {:ok, lv, _html} = open(conn, team)

    assert has_element?(lv, "#notification-safety-reports", "One email each, at once.")
    assert has_element?(lv, "#notification-safety-reports-who", "Every team admin")
    assert render(lv) =~ "The Dashboard lists safety reports too, until they are done."
  end

  # Opening the page stamps the user's login, so Sam is the third team admin.
  test "Who gets it reads picked, every, nobody, and picks all gone", %{conn: conn} do
    %{team: team, user: user} = member_with_login_fixture()
    manager_fixture(team, %{email: user.email, name: "Sam Rivera"})
    alex = logged_in_manager_fixture(team, %{name: "Alex Chen"})
    morgan = logged_in_manager_fixture(team, %{name: "Morgan Ellis"})
    gone = manager_fixture(team, %{name: "Never Logged"})

    {:ok, _team} = SaveTeamNotification.save(team, :get_help, :picked, [morgan.id, alex.id])
    {:ok, _team} = SaveTeamNotification.save(team, :certificates, :every, [])
    {:ok, _team} = SaveTeamNotification.save(team, :chores, :nobody, [])
    {:ok, lv, _html} = conn |> log_in_user(user) |> open(team)

    assert has_element?(lv, "#notification-get-help-who", "Alex Chen and Morgan Ellis")
    assert has_element?(lv, "#notification-get-help-who", "The team contacts Get help lists.")
    assert has_element?(lv, "#notification-certificates-who", "Every team admin (3)")

    assert has_element?(
             lv,
             "#notification-certificates-who",
             "Alex Chen, Morgan Ellis, and Sam Rivera"
           )

    assert has_element?(lv, "#notification-chores-who", "Nobody")
    assert has_element?(lv, "#notification-chores-who", "The Dashboard lists them.")

    {:ok, _team} = SaveTeamNotification.save(team, :get_help, :picked, [gone.id])
    {:ok, _team} = SaveTeamNotification.save(team, :chores, :picked, [gone.id])
    {:ok, lv, _html} = conn |> log_in_user(user) |> open(team)

    assert has_element?(lv, "#notification-get-help-who", "Nobody")
    assert has_element?(lv, "#notification-get-help-who", "Get help lists no team contacts.")
    assert has_element?(lv, "#notification-chores-who", "Every team admin (3)")
  end
end
