defmodule Web.CheckRunLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Repo

  alias App.Model.Check
  alias App.Model.EquipmentProblem

  @lines "# Outside\nTires: pressure and tread\nLights, signals, and horn"

  setup %{conn: conn} do
    %{team: team, member: member, user: user} = member_with_login_fixture(%{name: "Cameron Ruiz"})
    team = team |> Ecto.Changeset.change(checklists_enabled: true) |> Repo.update!()
    truck = equipment_item_fixture(team, %{title: "Truck 1", d4h_kind_id: 77, kind: "Truck"})

    weekly =
      checklist_fixture(team, %{
        name: "Weekly truck check",
        covers: :kind,
        d4h_kind_id: 77,
        lines: @lines,
        readings: ["Odometer (km)"]
      })

    noor = member_fixture(team, %{name: "Noor Aziz"})

    check_fixture(truck, weekly, noor, %{
      answers: %{"Tires: pressure and tread" => {:problem, "Rear left tire low, 30 psi"}},
      readings: [%{"name" => "Odometer (km)", "value" => "128410"}]
    })

    %{conn: log_in_user(conn, user), team: team, member: member, truck: truck, weekly: weekly}
  end

  defp run_path(team, item), do: ~p"/teams/#{team}/equipment/#{item.id}/checks/new"

  defp answer(lv, i, value), do: lv |> element("#check-line-#{i}-#{value}") |> render_click()

  defp fill_shot_b(lv) do
    answer(lv, 0, "problem")
    answer(lv, 1, "problem")

    lv
    |> form("#check-form", %{readings: %{"0" => "128,655"}, notes: %{"1" => "Left signal out"}})
    |> render_change()
  end

  defp submit(lv),
    do:
      lv
      |> form("#check-form", %{readings: %{"0" => "128,655"}, notes: %{"1" => "Left signal out"}})
      |> render_submit()

  test "a member saves shot B: one new problem, the open one reported again", ctx do
    %{conn: conn, team: team, truck: truck, member: member} = ctx
    {:ok, lv, _html} = live(conn, run_path(team, truck))

    assert has_element?(lv, "#open-problems", "1 open problem")
    assert has_element?(lv, "#open-problems", "Rear left tire low, 30 psi. Noor Aziz found it on")
    assert has_element?(lv, "#check-line-0", "Open since")
    assert has_element?(lv, "label", "Odometer (km)")
    assert render(lv) =~ "Last: 128,410 on"

    fill_shot_b(lv)
    assert has_element?(lv, "#check-line-0-same", "so it isn't added twice")
    assert has_element?(lv, "#check-line-0-problem[aria-pressed=true]")

    {:ok, lv, _html} = lv |> submit() |> follow_redirect(conn)
    assert has_element?(lv, "#flash-info", "Check saved.")

    [newest | _] = Check.for_item(truck)
    assert newest.member_id == member.id
    assert newest.readings == [%{"name" => "Odometer (km)", "value" => "128655"}]
    assert has_element?(lv, "#check-#{newest.id}", "2 problems")
    assert has_element?(lv, "#check-#{newest.id}", "128,655")
    assert truck |> EquipmentProblem.open_for_item() |> length() == 2
  end

  test "every line needs an answer, and a new problem says what's wrong", ctx do
    %{conn: conn, team: team, truck: truck} = ctx
    {:ok, lv, _html} = live(conn, run_path(team, truck))
    answer(lv, 1, "problem")
    lv |> form("#check-form", %{readings: %{"0" => "12"}}) |> render_submit()

    assert has_element?(lv, "#check-line-0 .text-danger-text", "Select OK, Problem, or Skip.")
    assert has_element?(lv, "#check-line-1", "Say what's wrong.")
    assert length(Check.for_item(truck)) == 1
  end

  test "a save after the checklist changed saves nothing", ctx do
    %{conn: conn, team: team, truck: truck, weekly: weekly} = ctx
    {:ok, lv, _html} = live(conn, run_path(team, truck))
    fill_shot_b(lv)

    weekly
    |> Ecto.Changeset.change(name: "Weekly truck check", updated_at: DateTime.utc_now())
    |> Repo.update!(force: true)

    submit(lv)
    assert has_element?(lv, "#flash-error", "Weekly truck check changed while you had it open.")
    assert length(Check.for_item(truck)) == 1
  end

  test "a save after the item was retired saves nothing", ctx do
    %{conn: conn, team: team, truck: truck} = ctx
    {:ok, lv, _html} = live(conn, run_path(team, truck))
    fill_shot_b(lv)
    truck |> Ecto.Changeset.change(status: "retired") |> Repo.update!()

    submit(lv)
    assert has_element?(lv, "#flash-error", "Weekly truck check no longer covers Truck 1.")
    assert has_element?(lv, "#no-checklist", "No checklist covers Truck 1.")
    assert length(Check.for_item(truck)) == 1
  end

  test "a save after Weekly stopped covering it opens Pre-trip, which still does", ctx do
    %{conn: conn, team: team, truck: truck, weekly: weekly} = ctx
    pre_trip = checklist_fixture(team, %{name: "Pre-trip", items: [truck]})
    {:ok, lv, _html} = live(conn, run_path(team, truck) <> "?checklist=#{weekly.id}")
    fill_shot_b(lv)
    weekly |> Ecto.Changeset.change(d4h_kind_id: 78) |> Repo.update!()

    submit(lv)
    assert has_element?(lv, "#flash-error", "Weekly truck check no longer covers Truck 1.")
    assert has_element?(lv, "#check_checklist option[selected][value=\"#{pre_trip.id}\"]")
    assert length(Check.for_item(truck)) == 1
  end

  test "?checklist= naming one that doesn't cover the item opens on one that does", ctx do
    %{conn: conn, team: team, truck: truck, weekly: weekly} = ctx
    other = checklist_fixture(team, %{name: "AED monthly"})
    {:ok, lv, _html} = live(conn, run_path(team, truck) <> "?checklist=#{other.id}")
    assert has_element?(lv, "#check_checklist option[selected][value=\"#{weekly.id}\"]")
  end

  test "a problem marked fixed while the page was open: nothing saved, the line shows as new",
       ctx do
    %{conn: conn, team: team, truck: truck} = ctx
    {:ok, lv, _html} = live(conn, run_path(team, truck))
    fill_shot_b(lv)
    [tires] = EquipmentProblem.open_for_item(truck)

    tires
    |> Ecto.Changeset.change(closed_at: DateTime.utc_now(), closed_as: :fixed)
    |> Repo.update!()

    submit(lv)

    assert has_element?(
             lv,
             "#check-line-0-closed.text-danger-text",
             "Marked fixed after you opened this check."
           )

    assert has_element?(lv, "#check_note_0")
    assert length(Check.for_item(truck)) == 1
  end

  test "a team admin on the roster saves as their own member with member logins off", ctx do
    %{team: team, truck: truck} = ctx
    team = team |> Ecto.Changeset.change(member_logins: false) |> Repo.update!()
    admin = App.AccountsFixtures.user_fixture()
    own = manager_fixture(team, %{email: admin.email, name: "Alex Admin"})
    conn = log_in_user(build_conn(), admin)

    {:ok, lv, _html} = live(conn, run_path(team, truck))
    fill_shot_b(lv)
    {:ok, _lv, _html} = lv |> submit() |> follow_redirect(conn)
    assert [%{member_id: member_id} | _] = Check.for_item(truck)
    assert member_id == own.id
  end

  test "a team admin viewing as a member saves nothing", ctx do
    %{team: team, truck: truck, member: member} = ctx
    admin = App.AccountsFixtures.user_fixture()
    manager_fixture(team, %{email: admin.email})

    conn =
      build_conn() |> log_in_user(admin) |> post(~p"/teams/#{team}/members/#{member}/view-as")

    {:ok, lv, _html} = live(conn, run_path(team, truck))
    assert has_element?(lv, "#check-save[disabled]")
    fill_shot_b(lv)
    submit(lv)
    assert has_element?(lv, "#flash-error", "so nothing is saved")
    assert length(Check.for_item(truck)) == 1
  end

  test "logged out, it goes to the login page", ctx do
    %{team: team, truck: truck} = ctx
    assert {:error, {:redirect, %{to: "/login"}}} = live(build_conn(), run_path(team, truck))
  end
end
