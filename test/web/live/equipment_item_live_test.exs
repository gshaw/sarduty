defmodule Web.EquipmentItemLiveTest do
  use Web.ConnCase, async: true

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.ChangeSet
  alias App.Model.ChangeSetRow
  alias App.Model.D4HChange
  alias App.Model.EquipmentProblem
  alias App.Model.EquipmentRetiredReason
  alias App.Repo

  test "shows the item's custom fields (#681)", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()

    custom_field_fixture(team, %{
      d4h_custom_field_id: 603,
      target: "equipment",
      title: "Equipment Description"
    })

    item = equipment_item_fixture(team, %{custom_values: %{"603" => "Orange dry bag"}})

    conn = log_in_user(conn, user)

    # Not in the sidebar (#705): Activities and Fields tabs.
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}")
    refute has_element?(lv, "#item-fields")
    assert has_element?(lv, "#item-activities")
    assert has_element?(lv, "nav.tabs a[href$='/fields']", "Fields")
    assert has_element?(lv, "#item-actions-change-fields[href$='/fields/edit']")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/fields")
    assert has_element?(lv, "#item-fields-603", "Orange dry bag")
    refute has_element?(lv, "#item-activities")
    assert has_element?(lv, "#item-fields-change[href$='/equipment/#{item.id}/fields/edit']")
  end

  test "Notes follow Serial number with their line breaks, only when the item has some (#1149)",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    item = equipment_item_fixture(team, %{serial: "S1", notes: "Spare battery\nin the lid"})
    plain = equipment_item_fixture(team, %{serial: "S2"})
    conn = log_in_user(conn, user)

    {:ok, lv, html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}")

    rows =
      html
      |> Floki.parse_document!()
      |> Floki.find("#item-details dt")
      |> Enum.map(fn dt -> dt |> Floki.text() |> String.trim() end)

    assert ["Serial number", "Notes" | _rest] = Enum.drop_while(rows, &(&1 != "Serial number"))
    assert has_element?(lv, "#item-notes.whitespace-pre-line")
    assert html =~ "Spare battery\nin the lid"

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{plain.id}")
    refute has_element?(lv, "#item-notes")
  end

  test "an item back in service shows no Retired on or Reason D4H left behind (#1149)",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()

    item =
      equipment_item_fixture(team, %{
        status: "operational",
        retired_at: ~U[2026-12-03 07:00:00Z],
        d4h_retired_reason_id: 17
      })

    Repo.insert!(%EquipmentRetiredReason{
      team_id: team.id,
      d4h_retired_reason_id: 17,
      title: "Expired"
    })

    {:ok, lv, _html} = live(log_in_user(conn, user), ~p"/teams/#{team}/equipment/#{item.id}")
    refute has_element?(lv, "#item-retired-on")
    refute has_element?(lv, "#item-retired-reason")
  end

  test "Brand and Model follow Category, each only when the item has one (#1142)", %{
    conn: conn
  } do
    %{user: user, team: team} = user_with_team_fixture()
    radio = equipment_item_fixture(team, %{brand: "Motorola", model: "APX 900"})
    plain = equipment_item_fixture(team)
    conn = log_in_user(conn, user)

    {:ok, _lv, html} = live(conn, ~p"/teams/#{team}/equipment/#{radio.id}")

    rows =
      html
      |> Floki.parse_document!()
      |> Floki.find("#item-details dt")
      |> Enum.map(fn dt -> dt |> Floki.text() |> String.trim() end)

    assert ["Category", "Brand", "Model" | _rest] = Enum.drop_while(rows, &(&1 != "Category"))
    assert html =~ "Motorola"
    assert html =~ "APX 900"

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{plain.id}")
    refute has_element?(lv, "#item-details dt", "Brand")
    refute has_element?(lv, "#item-details dt", "Model")
  end

  test "an item with no fields has Activities and History, no Fields", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    item = equipment_item_fixture(team)

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/equipment/#{item.id}")

    assert has_element?(lv, "#item-activities")
    assert has_element?(lv, "#item-status", "In service")
    refute has_element?(lv, "#item-status .badge")
    assert has_element?(lv, "nav.tabs a[href$='/history']", "History")
    refute has_element?(lv, "nav.tabs a[href$='/fields']")
    refute has_element?(lv, "#item-actions-change-fields")
  end

  test "Status has the badge the item's row has in a table", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    conn = log_in_user(conn, user)

    for {status, badge} <- [
          {"unserviceable", ".badge-danger"},
          {"lost", ".badge-danger"},
          {"retired", ".badge:not(.badge-danger)"}
        ] do
      item = equipment_item_fixture(team, %{status: status})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}")
      assert has_element?(lv, "#item-status #{badge}", String.capitalize(status))
    end
  end

  describe "the Activities tab's count (#1190)" do
    setup %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture()
      item = equipment_item_fixture(team)
      %{conn: log_in_user(conn, user), team: team, item: item}
    end

    defp use_on_activities(team, item, n) do
      for _ <- 1..n//1, do: equipment_usage_fixture(activity_fixture(team), item)
    end

    test "6 activities get the line over the table, under a hidden heading", %{
      conn: conn,
      team: team,
      item: item
    } do
      use_on_activities(team, item, 6)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}")

      assert has_element?(lv, "#item-activities #item-usages-count", "6 activities")
      assert has_element?(lv, "#item-activities h2.sr-only", ~r/^\s*Activities\s*$/)
    end

    test "5 activities get no line", %{conn: conn, team: team, item: item} do
      use_on_activities(team, item, 5)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}")

      assert has_element?(lv, "#item-usages")
      refute has_element?(lv, "#item-usages-count")
    end

    test "no activities: the sentence alone, no line and no 0", %{
      conn: conn,
      team: team,
      item: item
    } do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}")

      assert has_element?(lv, "#item-activities p", "No activities have this item.")
      refute has_element?(lv, "#item-usages-count")
      refute has_element?(lv, "#item-activities", "0")
    end
  end

  test "History shows Change item and what the refresh saw (#1014)", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    custom_field_fixture(team, %{d4h_custom_field_id: 604, target: "equipment", title: "Notes"})
    item = equipment_item_fixture(team, %{title: "AED 2"})

    change_set =
      ChangeSet.propose!(
        %ChangeSet{team_id: team.id, source: :edit, proposed_by_user_id: user.id},
        [
          %ChangeSetRow{
            action: :update_equipment_item,
            d4h_record_id: item.d4h_equipment_id,
            old_value: %{"custom_values" => %{"604" => nil}},
            new_value: %{"custom_values" => %{"604" => "Pads replaced"}}
          }
        ]
      )

    [row] = change_set.rows
    ChangeSetRow.record!(row, {:applied, item.d4h_equipment_id}, ~U[2026-11-10 18:00:00.000000Z])

    D4HChange.insert!(%D4HChange{
      team_id: team.id,
      equipment_item_id: item.id,
      record_kind: :equipment_item,
      action: :changed,
      fields: ["status"],
      old_value: %{"status" => "operational"},
      new_value: %{"status" => "unserviceable"},
      seen_after: ~U[2026-11-11 17:00:00.000000Z],
      seen_at: ~U[2026-11-11 17:10:00.000000Z]
    })

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/equipment/#{item.id}/history")

    assert page_title(lv) =~ "AED 2 · History"
    assert has_element?(lv, "#item-history", "Notes changed to Pads replaced")
    assert has_element?(lv, "#item-history", "Status changed from in service to unserviceable")
    assert has_element?(lv, "#item-history", "Someone outside SAR Duty")
    refute has_element?(lv, "#item-activities")
  end

  test "History on an item with none says so", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    item = equipment_item_fixture(team)

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/equipment/#{item.id}/history")

    assert has_element?(lv, "#item-history-empty", "November 2026")
  end

  defp actions(lv) do
    lv
    |> render()
    |> Floki.parse_document!()
    |> Floki.find("#item-actions li")
    |> Enum.map(&(&1 |> Floki.text() |> String.trim()))
  end

  test "Actions follow R21's order on both kinds of team (#1149)", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    custom_field_fixture(team, %{d4h_custom_field_id: 605, target: "equipment", title: "Size"})
    gps = equipment_item_fixture(team, %{status: "retired"})

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/equipment/#{gps.id}")

    assert actions(lv) ==
             ["Change item", "Change fields", "Return to service", "Open in D4H", "Delete item"]

    %{user: user, team: team} = records_team_with_user_fixture()
    truck = equipment_item_fixture(team)

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/equipment/#{truck.id}")

    assert actions(lv) == ["Change item", "Retire item", "Delete item"]
    refute has_element?(lv, "#item-retired-on")
    refute has_element?(lv, "#item-retired-reason")
  end

  describe "Checks tab (#407)" do
    setup %{conn: conn} do
      %{team: team, member: member, user: user} = member_with_login_fixture()
      team = team |> Ecto.Changeset.change(checklists_enabled: true) |> Repo.update!()
      truck = equipment_item_fixture(team, %{title: "Truck 1"})

      checklist =
        checklist_fixture(team, %{
          name: "Weekly truck check",
          items: [truck],
          lines: "Tires: pressure and tread\nLights, signals, and horn"
        })

      check =
        check_fixture(truck, checklist, member, %{
          answers: %{"Lights, signals, and horn" => {:problem, "Left signal out"}},
          readings: [%{"name" => "Odometer (km)", "value" => "128655"}]
        })

      %{
        conn: log_in_user(conn, user),
        team: team,
        truck: truck,
        check: check,
        checklist: checklist
      }
    end

    test "a member sees the checklists, the open problems, and the checks", ctx do
      %{conn: conn, team: team, truck: truck, check: check, checklist: checklist} = ctx
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{truck.id}/checks")

      assert has_element?(lv, "nav.tabs a[href$='/checks']", "Checks")
      assert has_element?(lv, "#item-checklist-#{checklist.id}", "Weekly truck check")
      assert has_element?(lv, "#item-checklist-#{checklist.id}", "Every week")
      refute has_element?(lv, "#item-checklist-#{checklist.id} td a", "Weekly truck check")
      assert has_element?(lv, "#item-problems", "Left signal out")
      assert has_element?(lv, "#check-#{check.id}", "1 problem")
      assert has_element?(lv, "#check-#{check.id} td[data-label='Odometer (km)']", "128,655")
      refute has_element?(lv, "#item-checks-tab a", "Run a check")
      refute has_element?(lv, "#item-checks-tab a", "Change checklist")
    end

    test "Run check opens the run page on that checklist", ctx do
      %{conn: conn, team: team, truck: truck, checklist: weekly} = ctx
      quick = checklist_fixture(team, %{name: "Quick check", items: [truck], lines: "Fuel"})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{truck.id}/checks")

      {:ok, run, _html} =
        lv
        |> element("#item-checklist-#{quick.id}-run")
        |> render_click()
        |> follow_redirect(conn)

      assert has_element?(run, "#check_checklist option[selected][value='#{quick.id}']")
      refute has_element?(run, "#check_checklist option[selected][value='#{weekly.id}']")
    end

    test "a checklist's name in the sidebar runs it, from any tab", ctx do
      %{conn: conn, team: team, truck: truck, checklist: checklist} = ctx
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{truck.id}")

      assert has_element?(lv, "#item-sidebar-checklists.action-list")
      refute has_element?(lv, "#item-sidebar-checklist-#{checklist.id}", "Every week")

      assert has_element?(
               lv,
               ~s{#item-sidebar-checklist-#{checklist.id} a[href="/teams/#{team.subdomain}/equipment/#{truck.id}/checks/new?checklist=#{checklist.id}"]},
               "Weekly truck check"
             )
    end

    test "a member gets no Mark fixed, and a mark-fixed event from one changes nothing", ctx do
      %{conn: conn, team: team, truck: truck} = ctx
      [problem] = EquipmentProblem.open_for_item(truck)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{truck.id}/checks")
      refute has_element?(lv, "#problem-#{problem.id}-fix")

      render_hook(lv, "ask-fix", %{"id" => problem.id})
      render_hook(lv, "mark-fixed", %{})
      refute Repo.reload!(problem).closed_at
    end

    test "a team admin gets Mark fixed on the tab, and the checklist's page by its name", ctx do
      %{team: team, truck: truck, checklist: checklist} = ctx
      [problem] = EquipmentProblem.open_for_item(truck)
      admin = App.AccountsFixtures.user_fixture()
      manager_fixture(team, %{email: admin.email})
      conn = log_in_user(build_conn(), admin)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{truck.id}/checks")
      assert has_element?(lv, "#problem-#{problem.id}-fix", "Mark fixed")

      assert has_element?(
               lv,
               "#item-checklist-#{checklist.id} td a[href='/teams/#{team.subdomain}/checks/#{checklist.id}']",
               "Weekly truck check"
             )

      assert has_element?(lv, "#item-checklist-#{checklist.id}-run", "Run check")
      refute has_element?(lv, "#item-checks-tab a", "Change checklist")

      assert has_element?(
               lv,
               ~s{#item-sidebar-checklist-#{checklist.id} a[href="/teams/#{team.subdomain}/equipment/#{truck.id}/checks/new?checklist=#{checklist.id}"]},
               "Weekly truck check"
             )

      assert has_element?(
               lv,
               "#item-print-sticker[href='/teams/#{team.subdomain}/equipment/#{truck.id}/sticker/pdf']"
             )

      radio = equipment_item_fixture(team, %{title: "Radio 1"})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{radio.id}")
      refute has_element?(lv, "#item-print-sticker")
    end

    test "Delete item says the item's checks go too, with Checklists on or off", ctx do
      %{team: team, truck: truck, checklist: checklist} = ctx
      admin = App.AccountsFixtures.user_fixture()
      manager_fixture(team, %{email: admin.email})
      conn = log_in_user(build_conn(), admin)
      member = member_fixture(team)
      radio = equipment_item_fixture(team, %{title: "Radio 1"})

      confirms? = fn item, gone ->
        {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}")

        text =
          "Delete #{item.title}? Its activities lose it too#{gone} To keep its history, retire it instead."

        has_element?(lv, ~s{#item-delete[data-confirm="#{text}"]})
      end

      App.Repo.delete_all(App.Model.Check)
      assert confirms?.(truck, ".")
      check_fixture(truck, checklist, member)
      assert confirms?.(truck, ", and its 1 check is deleted.")
      for _ <- 1..11, do: check_fixture(truck, checklist, member)
      assert confirms?.(truck, ", and its 12 checks are deleted.")
      for _ <- 1..3, do: record_file_fixture(truck)
      team |> Ecto.Changeset.change(checklists_enabled: false) |> Repo.update!()
      assert confirms?.(truck, ", and its 3 files and 12 checks are deleted.")
      assert confirms?.(radio, ".")
    end

    test "a check by a member who has since retired shows Retired", ctx do
      %{conn: conn, team: team, truck: truck, checklist: checklist} = ctx
      gone = member_fixture(team, %{name: "Noor Aziz", left_at: ~U[2026-01-01 00:00:00Z]})
      check = check_fixture(truck, checklist, gone, %{})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{truck.id}/checks")

      assert has_element?(lv, "#check-#{check.id} .badge", "Retired")
    end

    test "an item with no checklist and no check has no Checks tab", ctx do
      %{conn: conn, team: team} = ctx
      radio = equipment_item_fixture(team, %{title: "Radio 1"})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{radio.id}")
      refute has_element?(lv, "nav.tabs a[href$='/checks']")
      assert_error_sent 404, fn -> get(conn, ~p"/teams/#{team}/equipment/#{radio.id}/checks") end
    end

    test "with checklists off, the tab is not found", ctx do
      %{conn: conn, team: team, truck: truck} = ctx
      team |> Ecto.Changeset.change(checklists_enabled: false) |> Repo.update!()
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{truck.id}")
      refute has_element?(lv, "nav.tabs a[href$='/checks']")
      assert_error_sent 404, fn -> get(conn, ~p"/teams/#{team}/equipment/#{truck.id}/checks") end

      assert_error_sent 404, fn ->
        get(conn, ~p"/teams/#{team}/equipment/#{truck.id}/checks/new")
      end
    end
  end
end
