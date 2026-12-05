defmodule Web.Settings.NotificationLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.TeamNotification
  alias App.Operation.SaveTeamNotification

  setup %{conn: conn} do
    %{team: team, user: user} = member_with_login_fixture()
    manager_fixture(team, %{email: user.email, name: "Sam Rivera"})
    alex = logged_in_manager_fixture(team, %{name: "Alex Chen"})
    morgan = logged_in_manager_fixture(team, %{name: "Morgan Ellis"})
    %{conn: log_in_user(conn, user), team: team, alex: alex, morgan: morgan}
  end

  defp open(conn, team, slug), do: live(conn, ~p"/teams/#{team}/settings/notifications/#{slug}")

  defp submit(lv, params),
    do: lv |> form("#notification-form", notification: params) |> render_submit()

  test "the page names the notification and what its email says", %{conn: conn, team: team} do
    {:ok, lv, _html} = open(conn, team, "chores")

    assert has_element?(lv, "nav a[href='/teams/#{team.subdomain}/settings/notifications']")
    assert has_element?(lv, "h2", "Who gets chores")
    assert render(lv) =~ "Never what they did."
    assert has_element?(lv, "#notification-who-nobody[checked]")
    assert render(lv) =~ "The Dashboard lists waiting chores for every team admin."
  end

  test "Every team admin names one per email; each gets a check box", %{conn: conn, team: team} do
    twin = manager_fixture(team, %{name: "Zed Twin", email: "Alex@Example.com"})
    alex = App.Repo.get_by!(App.Model.Member, team_id: team.id, name: "Alex Chen")
    twin |> Ecto.Changeset.change(email: alex.email) |> App.Repo.update!()
    {:ok, lv, _html} = open(conn, team, "chores")

    refute has_element?(lv, "#notification-who", "Zed Twin")
    lv |> element("#notification-form") |> render_change(%{notification: %{who: "picked"}})
    assert has_element?(lv, "#notification-pick-#{twin.id}")
  end

  test "saves each choice and returns to the tab", %{conn: conn, team: team, alex: alex} do
    {:ok, lv, _html} = open(conn, team, "chores")
    lv |> element("#notification-form") |> render_change(%{notification: %{who: "picked"}})
    assert has_element?(lv, "#notification-pick-#{alex.id}")
    assert render(lv) =~ "Team admins who have not logged in to SAR Duty are not listed."

    {:ok, tab, html} =
      lv
      |> submit(%{who: "picked", member_ids: ["", to_string(alex.id)]})
      |> follow_redirect(conn, ~p"/teams/#{team}/settings/notifications")

    assert html =~ "Notification saved."
    assert has_element?(tab, "#notification-chores-who", "Alex Chen")

    assert TeamNotification.get_setting(team, :chores) == %{who: :picked, pick_ids: [alex.id]}

    for who <- ["every", "nobody"] do
      {:ok, lv, _html} = open(conn, team, "chores")
      assert {:error, {:live_redirect, _}} = submit(lv, %{who: who})
      expected = String.to_existing_atom(who)
      assert %{who: ^expected, pick_ids: []} = TeamNotification.get_setting(team, :chores)
    end
  end

  test "picked with nobody checked shows the error and saves nothing",
       %{conn: conn, team: team, alex: alex} do
    {:ok, _team} = SaveTeamNotification.save(team, :get_help, :picked, [alex.id])
    {:ok, lv, _html} = open(conn, team, "get-help")
    assert has_element?(lv, "#notification-pick-#{alex.id}[checked]")

    submit(lv, %{who: "picked", member_ids: [""]})

    assert has_element?(
             lv,
             "#notification-who",
             "Select at least one team admin, or select Nobody."
           )

    assert TeamNotification.get_setting(team, :get_help) == %{who: :picked, pick_ids: [alex.id]}
  end

  test "a member id the page doesn't list is refused", %{conn: conn, team: team, alex: alex} do
    stranger = manager_fixture(team, %{name: "Never Logged"})
    other_team = team_fixture()
    outsider = logged_in_manager_fixture(other_team)

    for id <- [stranger.id, outsider.id] do
      {:ok, lv, _html} = open(conn, team, "chores")
      lv |> element("#notification-form") |> render_change(%{notification: %{who: "picked"}})

      render_submit(lv, "save", %{
        "notification" => %{
          "who" => "picked",
          "member_ids" => [to_string(alex.id), to_string(id)]
        }
      })

      assert has_element?(lv, "#notification-who", "Select only team admins in the list.")
      assert TeamNotification.get_setting(team, :chores) == %{who: :nobody, pick_ids: []}
    end
  end

  test "an unknown kind, and one whose feature is off, is not found", %{conn: conn, team: team} do
    assert_raise Web.Status.NotFound, fn -> open(conn, team, "safety-reports") end

    team |> Ecto.Changeset.change(chores_enabled: false) |> App.Repo.update!()
    assert_raise Web.Status.NotFound, fn -> open(conn, team, "chores") end
    assert {:ok, _lv, _html} = open(conn, team, "certificates")
  end
end
