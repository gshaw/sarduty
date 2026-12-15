defmodule Web.CheckCollectionLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Repo

  alias App.Model.Team

  defp checklists_on(team),
    do: team |> Ecto.Changeset.change(checklists_enabled: true) |> Repo.update!()

  test "a member opens on Yours, with no Checklists tile and no Add checklist", %{conn: conn} do
    %{team: team, member: member, user: user} = member_with_login_fixture()
    team = checklists_on(team)
    item = equipment_item_fixture(team, %{title: "Truck 1"})
    checklist = checklist_fixture(team, %{name: "Weekly truck check", items: [item]})
    check = check_fixture(item, checklist, member)
    conn = log_in_user(conn, user)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/checks")
    assert has_element?(lv, "#your-checks")
    assert has_element?(lv, "#check-#{check.id}", "Weekly truck check")
    assert has_element?(lv, "#check-#{check.id}", "OK")
    refute has_element?(lv, "#checks-view-checklists")
    refute has_element?(lv, "#checklist-add")
    assert has_element?(lv, "#side-nav-checks[aria-current=page]")

    assert_error_sent 404, fn -> get(conn, ~p"/teams/#{team}/checks?view=problems") end
    assert_error_sent 404, fn -> get(conn, ~p"/teams/#{team}/checks?view=checklists") end
  end

  test "a team admin opens on Checklists", %{conn: conn} do
    %{team: team, user: user} = user_with_team_fixture()
    team = checklists_on(team)
    items = for n <- 1..4, do: equipment_item_fixture(team, %{title: "Radio #{n}"})
    checklist_fixture(team, %{name: "Radio batteries", items: items})

    {:ok, lv, _html} = live(log_in_user(conn, user), ~p"/teams/#{team}/checks")
    assert has_element?(lv, "#checks-view-checklists[aria-current]")
    assert has_element?(lv, "#checklists-table", "Radio batteries")
    assert has_element?(lv, "#checklists-table", "Radio 1 and 3 more")
    assert has_element?(lv, "#checklists-table", "Every week")
    assert has_element?(lv, "#checklists-table", "Everyone")
    assert has_element?(lv, "#checklist-add")
    assert has_element?(lv, "#checks-view-yours")
  end

  test "with checklists off, Checks is not found", %{conn: conn} do
    %{team: team, user: user} = user_with_team_fixture()
    refute Team.checklists?(team)
    assert_error_sent 404, fn -> get(log_in_user(conn, user), ~p"/teams/#{team}/checks") end
  end
end
