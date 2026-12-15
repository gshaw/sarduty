defmodule Web.CheckRunLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.ChangeSet
  alias App.Model.Check
  alias App.Model.EquipmentProblem
  alias App.RecordsStub
  alias App.Repo

  @lines "# Outside\nTires: pressure and tread\nLights, signals, and horn"

  setup %{conn: conn} do
    %{team: team, member: member, user: user} = member_with_login_fixture(%{name: "Cameron Ruiz"})

    team =
      team
      |> Ecto.Changeset.change(checklists_enabled: true, d4h_access_key: "key")
      |> Repo.update!()

    truck =
      equipment_item_fixture(team, %{
        title: "Truck 1",
        d4h_equipment_id: 30,
        d4h_kind_id: 77,
        kind: "Truck"
      })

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

  defp submit(lv, out \\ %{}),
    do:
      lv
      |> form("#check-form", %{
        readings: %{"0" => "128,655"},
        notes: %{"1" => "Left signal out"},
        out: out
      })
      |> render_submit()

  # The service has Truck 1 at `status`; a write answers `reply`.
  defp stub_service(status, reply \\ fn _method, _path, _body -> {200, %{"id" => 30}} end),
    do: RecordsStub.stub(reply, %{"/equipment/30" => %{"id" => 30, "status" => status}})

  defp admin_conn(team) do
    admin = App.AccountsFixtures.user_fixture()
    manager_fixture(team, %{email: admin.email, name: "Alex Admin"})
    log_in_user(build_conn(), admin)
  end

  describe "taking it out of service (R31)" do
    test "the box on a new problem sends Unserviceable, from a set of source checks", ctx do
      %{conn: conn, team: team, truck: truck} = ctx
      stub_service("OPERATIONAL")
      {:ok, lv, _html} = live(conn, run_path(team, truck))
      fill_shot_b(lv)
      assert has_element?(lv, "#check_out_0")
      assert has_element?(lv, "#check-line-1", "Take Truck 1 out of service")

      assert has_element?(
               lv,
               "#check-line-1",
               "It shows Unserviceable until a team admin returns it to service."
             )

      {:ok, lv, _html} = lv |> submit(%{"1" => "true"}) |> follow_redirect(conn)
      assert has_element?(lv, "#flash-info", "Check saved.")
      assert_received {:records, "PATCH", "/equipment/30", %{"status" => "UNSERVICEABLE"}}
      assert [%ChangeSet{source: :checks}] = Repo.all(ChangeSet)

      [newest | _] = Check.for_item(truck)
      assert newest.change_set_row_id
      assert has_element?(lv, "#check-#{newest.id}", "2 problems")

      {:ok, check_page, _html} =
        live(conn, ~p"/teams/#{team}/equipment/#{truck.id}/checks/#{newest.id}")

      assert has_element?(check_page, "#check-answer-2-out", "Took Truck 1 out of service")
      refute has_element?(check_page, "#check-answer-1-out")

      {:ok, history, _html} =
        live(admin_conn(team), ~p"/teams/#{team}/equipment/#{truck.id}/history")

      assert render(history) =~ "SAR Duty (checks)"
    end

    test "refused, the check and its problem stay saved and the page says so", ctx do
      %{conn: conn, team: team, truck: truck} = ctx
      stub_service("OPERATIONAL", fn _method, _path, _body -> {403, %{"message" => "No."}} end)
      {:ok, lv, _html} = live(conn, run_path(team, truck))
      fill_shot_b(lv)

      {:ok, lv, _html} = lv |> submit(%{"1" => "true"}) |> follow_redirect(conn)

      assert has_element?(
               lv,
               "#flash-error",
               "Check saved, but Truck 1 wasn't taken out of service."
             )

      [newest | _] = Check.for_item(truck)
      refute newest.change_set_row_id
      assert truck |> EquipmentProblem.open_for_item() |> length() == 2
      assert Repo.reload!(truck).status == "operational"

      {:ok, check_page, _html} =
        live(conn, ~p"/teams/#{team}/equipment/#{truck.id}/checks/#{newest.id}")

      assert has_element?(
               check_page,
               "#check-answer-2-out",
               "Asked to take Truck 1 out of service"
             )
    end

    test "with the service already Unserviceable, the check only asks", ctx do
      %{conn: conn, team: team, truck: truck} = ctx
      stub_service("UNSERVICEABLE")
      {:ok, lv, _html} = live(conn, run_path(team, truck))
      fill_shot_b(lv)
      {:ok, _lv, _html} = lv |> submit(%{"0" => "true"}) |> follow_redirect(conn)
      refute_received {:records, "PATCH", _path, _body}
      assert [%{change_set_row_id: nil} | _] = Check.for_item(truck)
    end

    test "with no box checked, nothing is read or sent", ctx do
      %{conn: conn, team: team, truck: truck} = ctx
      {:ok, lv, _html} = live(conn, run_path(team, truck))
      fill_shot_b(lv)
      {:ok, lv, _html} = lv |> submit() |> follow_redirect(conn)
      assert has_element?(lv, "#flash-info", "Check saved.")
      assert Repo.all(ChangeSet) == []
    end
  end

  describe "All OK (R47)" do
    test "keeps a Problem with its note and box, and a Skip, and marks the rest OK", ctx do
      %{conn: conn, team: team, truck: truck} = ctx
      lines = "Tires\nLights\nWipers\nHorn"
      checklist_fixture(team, %{name: "A pre-trip", items: [truck], lines: lines})
      {:ok, lv, _html} = live(conn, run_path(team, truck) <> "?checklist=#{pre_trip_id(team)}")

      answer(lv, 1, "problem")
      answer(lv, 2, "skip")

      lv
      |> form("#check-form", %{notes: %{"1" => "Left signal out"}, out: %{"1" => "true"}})
      |> render_change()

      lv |> element("#check-all-ok") |> render_click()

      assert has_element?(lv, "#check-line-0-ok[aria-pressed=true]")
      assert has_element?(lv, "#check-line-1-problem[aria-pressed=true]")
      assert has_element?(lv, "#check-line-2-skip[aria-pressed=true]")
      assert has_element?(lv, "#check-line-3-ok[aria-pressed=true]")
      assert has_element?(lv, "#check_note_1[value='Left signal out']")
      assert has_element?(lv, "#check_out_1[checked]")
    end

    test "on a fresh page, then saved, reads OK", ctx do
      %{conn: conn, team: team, truck: truck} = ctx
      checklist_fixture(team, %{name: "A pre-trip", items: [truck], lines: "Tires\nLights"})
      {:ok, lv, _html} = live(conn, run_path(team, truck) <> "?checklist=#{pre_trip_id(team)}")
      lv |> element("#check-all-ok") |> render_click()
      {:ok, lv, _html} = lv |> form("#check-form") |> render_submit() |> follow_redirect(conn)
      [newest | _] = Check.for_item(truck)
      assert has_element?(lv, "#check-#{newest.id}", "OK")
    end
  end

  defp pre_trip_id(team),
    do: App.Model.Checklist |> Repo.get_by!(team_id: team.id, name: "A pre-trip") |> Map.get(:id)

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

  test "with no ?checklist=, it opens on the one due soonest, not the first A to Z (R18)", ctx do
    %{conn: conn, team: team, member: member, truck: truck, weekly: weekly} = ctx

    brakes =
      checklist_fixture(team, %{name: "Brake check", items: [truck], how_often: :every_4_weeks})

    check_fixture(truck, brakes, member)
    {:ok, lv, _html} = live(conn, run_path(team, truck))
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

  describe "Check several (R48–R54)" do
    setup %{team: team} do
      pfds =
        for n <- 1..3 do
          equipment_item_fixture(team, %{
            title: "PFD #{n}",
            d4h_equipment_id: 40 + n,
            d4h_kind_id: 88,
            kind: "PFD"
          })
        end

      pfd_check =
        checklist_fixture(team, %{
          name: "PFD check",
          covers: :kind,
          d4h_kind_id: 88,
          lines: "Buckles\nStraps",
          readings: ["Inflation (psi)"]
        })

      [pfd1, pfd2, pfd3] = pfds
      %{pfd1: pfd1, pfd2: pfd2, pfd3: pfd3, pfd_check: pfd_check}
    end

    defp scan(lv, team, item), do: render_hook(lv, "scanned", %{"code" => sticker(team, item)})

    defp sticker(team, item), do: Web.CheckSticker.url(team, item)

    defp readings(lv, own_value, others) do
      several =
        Map.new(others, fn {item, value} -> {"#{item.id}", %{readings: %{"0" => value}}} end)

      lv
      |> form("#check-form", %{readings: %{"0" => own_value}, several: several})
      |> render_change()
    end

    defp scan_two(ctx) do
      %{conn: conn, team: team, pfd1: pfd1, pfd2: pfd2, pfd3: pfd3} = ctx
      {:ok, lv, _html} = live(conn, run_path(team, pfd1))
      assert has_element?(lv, "#check-scanner", "Check several")
      scan(lv, team, pfd2)
      assert has_element?(lv, "#check-scanner-result", "Added PFD 2.")
      scan(lv, team, pfd3)
      lv
    end

    test "scanning PFD 2 and 3 lists them, and Save checks saves one check each", ctx do
      %{conn: conn, team: team, pfd1: pfd1, pfd2: pfd2, pfd3: pfd3} = ctx
      lv = scan_two(ctx)

      assert has_element?(lv, "#check-checklist-name", "PFD check")
      refute has_element?(lv, "#check_checklist")
      assert has_element?(lv, "#check-item-#{pfd1.id}-result", "All OK")
      assert has_element?(lv, "#check-save", "Save checks")

      readings(lv, "5", [{pfd2, "6"}, {pfd3, "7"}])
      html = lv |> form("#check-form") |> render_submit()
      {:ok, yours, _html} = follow_redirect(html, conn, ~p"/teams/#{team}/checks?view=yours")
      assert has_element?(yours, "#flash-info", "Saved 3 checks.")

      for {item, value} <- [{pfd1, "5"}, {pfd2, "6"}, {pfd3, "7"}] do
        assert [%{readings: [%{"value" => ^value}]} = check] = Check.for_item(item)
        {:ok, tab, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/checks")
        assert has_element?(tab, "#check-#{check.id}", "OK")
      end
    end

    test "a Problem with its box on PFD 3 adds one problem and one row for PFD 3 alone", ctx do
      %{conn: conn, pfd3: pfd3} = ctx

      RecordsStub.stub(fn _method, _path, _body -> {200, %{"id" => 43}} end, %{
        "/equipment/43" => %{"id" => 43, "status" => "OPERATIONAL"}
      })

      lv = scan_two(ctx)
      lv |> element("#check-item-#{pfd3.id}-open") |> render_click()
      lv |> element("#check-#{pfd3.id}-line-0-problem") |> render_click()
      assert has_element?(lv, "#check-item-#{pfd3.id}-result", "1 problem")

      lv
      |> form("#check-form", %{
        readings: %{"0" => "5"},
        several: %{
          "#{ctx.pfd2.id}" => %{readings: %{"0" => "6"}},
          "#{pfd3.id}" => %{
            readings: %{"0" => "7"},
            notes: %{"0" => "Buckle cracked"},
            out: %{"0" => "true"}
          }
        }
      })
      |> render_submit()
      |> follow_redirect(conn)

      assert [%{note: "Buckle cracked"}] = EquipmentProblem.open_for_item(pfd3)
      assert [row] = Repo.all(App.Model.ChangeSetRow)
      assert row.d4h_record_id == 43
      assert [%ChangeSet{source: :checks}] = Repo.all(ChangeSet)
    end

    test "a scan of another item, or something that isn't a sticker, says so", ctx do
      %{conn: conn, team: team, pfd1: pfd1, truck: truck} = ctx
      {:ok, lv, _html} = live(conn, run_path(team, pfd1))

      scan(lv, team, truck)
      assert has_element?(lv, "#check-scanner-result", "Truck 1 isn't on PFD check.")
      render_hook(lv, "scanned", %{"code" => "hello"})
      assert has_element?(lv, "#check-scanner-result", "That isn't a #{team.name} sticker.")
      scan(lv, team, pfd1)
      refute has_element?(lv, "#check-list")
    end

    test "an empty reading saves nothing and opens its item with the error", ctx do
      %{pfd1: pfd1, pfd2: pfd2, pfd3: pfd3} = ctx
      lv = scan_two(ctx)
      readings(lv, "5", [{pfd2, ""}, {pfd3, "7"}])
      lv |> form("#check-form") |> render_submit()

      assert has_element?(lv, "#check-item-#{pfd2.id}", "Enter a number, like 128655.")
      assert has_element?(lv, "#check-#{pfd2.id}-line-0")
      refute has_element?(lv, "#check-#{pfd3.id}-line-0")
      assert Enum.all?([pfd1, pfd2, pfd3], &(Check.for_item(&1) == []))
    end

    test "a save after PFD 3 was retired saves the other two and keeps PFD 3", ctx do
      %{pfd1: pfd1, pfd2: pfd2, pfd3: pfd3} = ctx
      lv = scan_two(ctx)
      readings(lv, "5", [{pfd2, "6"}, {pfd3, "7"}])
      pfd3 |> Ecto.Changeset.change(status: "retired") |> Repo.update!()
      lv |> form("#check-form") |> render_submit()

      assert has_element?(lv, "#flash-info", "Saved 2 checks.")

      assert has_element?(
               lv,
               "#check-item-#{pfd3.id}-message",
               "PFD check no longer covers PFD 3."
             )

      refute has_element?(lv, "#check-item-#{pfd1.id}")
      refute has_element?(lv, "#check-item-#{pfd2.id}")
      assert length(Check.for_item(pfd1)) == 1
      assert length(Check.for_item(pfd2)) == 1
      assert Check.for_item(pfd3) == []
    end

    test "a save after the checklist changed saves none", ctx do
      %{pfd1: pfd1, pfd2: pfd2, pfd3: pfd3, pfd_check: pfd_check} = ctx
      lv = scan_two(ctx)
      readings(lv, "5", [{pfd2, "6"}, {pfd3, "7"}])

      pfd_check
      |> Ecto.Changeset.change(updated_at: DateTime.add(DateTime.utc_now(), 5))
      |> Repo.update!(force: true)

      lv |> form("#check-form") |> render_submit()
      assert has_element?(lv, "#flash-error", "PFD check changed while you had it open.")
      assert Enum.all?([pfd1, pfd2, pfd3], &(Check.for_item(&1) == []))
    end

    test "Remove takes a scanned PFD off, and the page's own item has none", ctx do
      %{conn: conn, pfd1: pfd1, pfd2: pfd2, pfd3: pfd3} = ctx
      lv = scan_two(ctx)
      refute has_element?(lv, "#check-item-#{pfd1.id}-remove")
      lv |> element("#check-item-#{pfd3.id}-remove") |> render_click()
      refute has_element?(lv, "#check-item-#{pfd3.id}")

      readings(lv, "5", [{pfd2, "6"}])
      lv |> form("#check-form") |> render_submit() |> follow_redirect(conn)
      assert length(Check.for_item(pfd2)) == 1
      assert Check.for_item(pfd3) == []
    end

    test "someone with no own member gets no Check several", ctx do
      %{team: team, pfd1: pfd1} = ctx
      admin = App.AccountsFixtures.user_fixture() |> make_admin()
      {:ok, lv, _html} = live(log_in_user(build_conn(), admin), run_path(team, pfd1))
      assert has_element?(lv, "#check-no-member")
      refute has_element?(lv, "#check-several")
    end

    test "a team admin viewing as a member can scan, and Save checks changes nothing", ctx do
      %{team: team, member: member, pfd1: pfd1, pfd2: pfd2} = ctx
      admin = App.AccountsFixtures.user_fixture()
      manager_fixture(team, %{email: admin.email})

      conn =
        build_conn() |> log_in_user(admin) |> post(~p"/teams/#{team}/members/#{member}/view-as")

      {:ok, lv, _html} = live(conn, run_path(team, pfd1))
      scan(lv, team, pfd2)
      assert has_element?(lv, "#check-item-#{pfd2.id}")
      assert has_element?(lv, "#check-save[disabled]", "Save checks")
      readings(lv, "5", [{pfd2, "6"}])
      lv |> form("#check-form") |> render_submit()
      assert has_element?(lv, "#flash-error", "so nothing is saved")
      assert Check.for_item(pfd2) == []
    end
  end

  test "logged out, it goes to the login page", ctx do
    %{team: team, truck: truck} = ctx
    assert {:error, {:redirect, %{to: "/login"}}} = live(build_conn(), run_path(team, truck))
  end
end
