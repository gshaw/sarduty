defmodule Web.EquipmentItemLiveTest do
  use Web.ConnCase, async: true

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.ChangeSet
  alias App.Model.ChangeSetRow
  alias App.Model.D4HChange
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
    assert has_element?(lv, "#item-details dd", "In service")
    assert has_element?(lv, "nav.tabs a[href$='/history']", "History")
    refute has_element?(lv, "nav.tabs a[href$='/fields']")
    refute has_element?(lv, "#item-actions-change-fields")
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
end
