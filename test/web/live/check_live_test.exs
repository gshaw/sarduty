defmodule Web.CheckLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.EquipmentProblem
  alias App.Repo

  setup %{conn: conn} do
    %{team: team, member: member, user: user} = member_with_login_fixture(%{name: "Cameron Ruiz"})
    team = team |> Ecto.Changeset.change(checklists_enabled: true) |> Repo.update!()
    truck = equipment_item_fixture(team, %{title: "Truck 1"})

    checklist =
      checklist_fixture(team, %{
        name: "Weekly truck check",
        items: [truck],
        lines: "# Outside\nTires: pressure and tread\nLights, signals, and horn\nBody and mirrors"
      })

    %{
      conn: log_in_user(conn, user),
      team: team,
      member: member,
      truck: truck,
      checklist: checklist
    }
  end

  test "a saved check reads each answer, Skipped, and its problem's state", ctx do
    %{conn: conn, team: team, member: member, truck: truck, checklist: checklist} = ctx

    check =
      check_fixture(truck, checklist, member, %{
        at: ~U[2026-12-14 18:00:00.000000Z],
        answers: %{
          "Lights, signals, and horn" => {:problem, "Left signal out"},
          "Body and mirrors" => {:skip, nil}
        },
        readings: [%{"name" => "Odometer (km)", "value" => "128655"}]
      })

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{truck.id}/checks/#{check.id}")
    assert has_element?(lv, "h1", "Weekly truck check on Dec 14, 2026")
    assert has_element?(lv, "#check-member", "Cameron Ruiz")
    assert has_element?(lv, "#check-readings", "128,655")
    assert has_element?(lv, "#check-answer-0 h2", "Outside")
    assert has_element?(lv, "#check-answer-1", "OK")
    assert has_element?(lv, "#check-answer-2", "Problem")
    assert has_element?(lv, "#check-answer-2", "Left signal out")
    assert has_element?(lv, "#check-answer-2", "Open")
    assert has_element?(lv, "#check-answer-3", "Skipped")

    [problem] = EquipmentProblem.open_for_item(truck)

    problem
    |> Ecto.Changeset.change(closed_at: ~U[2026-12-15 18:00:00.000000Z], closed_as: :fixed)
    |> Repo.update!()

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{truck.id}/checks/#{check.id}")
    assert has_element?(lv, "#check-answer-2", "Fixed on Dec 15, 2026")
  end

  test "a check's id under another item is not found", ctx do
    %{conn: conn, team: team, member: member, truck: truck, checklist: checklist} = ctx
    check = check_fixture(truck, checklist, member)
    other = equipment_item_fixture(team, %{title: "Truck 2"})

    assert_error_sent 404, fn ->
      get(conn, ~p"/teams/#{team}/equipment/#{other.id}/checks/#{check.id}")
    end
  end
end
