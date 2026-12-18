defmodule Web.EquipmentItemFormLiveTest do
  # Equipment items of a team on SAR Duty Records (#271, docs/records.md).
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentKind
  alias App.Model.EquipmentLabel
  alias App.Model.EquipmentLabelRun
  alias App.Operation.ApplyEdit
  alias App.RecordsStub
  alias App.Repo

  setup %{conn: conn} do
    %{user: user, team: team} = records_team_with_user_fixture(%{d4h_access_key: "sdr_key"})

    Repo.insert!(%EquipmentKind{
      team_id: team.id,
      d4h_kind_id: 7,
      title: "Radio",
      item_type: "equipment"
    })

    %{conn: log_in_user(conn, user), team: team}
  end

  defp records_item(team, attrs),
    do: equipment_item_fixture(team, Map.put_new(attrs, :d4h_kind_id, 7))

  defp stub, do: RecordsStub.stub(&reply/3)

  defp reply("POST", "/equipment-locations", body), do: {200, Map.put(body, "id", 5)}

  defp reply("DELETE", "/equipment/" <> _id, _body), do: {200, %{}}

  defp reply(_method, _path, body),
    do: {200, Map.merge(%{"id" => 99, "ref" => "RESCUE 1", "type" => "VEHICLE"}, body || %{})}

  test "an item is added in a new place", %{conn: conn, team: team} do
    stub()
    {:ok, list, _html} = live(conn, ~p"/teams/#{team}/equipment")
    assert has_element?(list, "#equipment-add")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new")
    assert has_element?(lv, ~s|#equipment-item-cancel[href="#{~p"/teams/#{team}/equipment"}"]|)

    lv
    |> form("#equipment-item-form", form: %{place: "new"})
    |> render_change()

    lv
    |> form("#equipment-item-form",
      form: %{
        title: "RESCUE 1",
        item_type: "vehicle",
        place: "new",
        new_place: "Hall",
        barcode: "R1",
        expires_on: "2027-01-01",
        d4h_kind_id: "7"
      }
    )
    |> render_submit()

    assert_received {:records, "POST", "/equipment-locations", %{"title" => "Hall"}}

    assert_received {:records, "POST", "/equipment", body}

    assert body == %{
             "ref" => "RESCUE 1",
             "type" => "VEHICLE",
             "status" => "OPERATIONAL",
             "barcode" => "R1",
             "serial" => nil,
             "brandId" => nil,
             "modelId" => nil,
             "notes" => nil,
             "kindId" => 7,
             "location" => %{"resourceType" => "EquipmentLocation", "id" => 5},
             "dateExpires" => "2027-01-01T07:00:00Z"
           }
  end

  test "Notes come last, keep their line breaks, and an emptied box clears them (#1149)",
       %{conn: conn, team: team} do
    stub()
    item = records_item(team, %{d4h_equipment_id: 13, notes: "Spare battery"})

    {:ok, lv, html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")
    assert html |> labels() |> List.last() == "Notes (optional)"

    lv
    |> form("#equipment-item-form", form: %{notes: "Spare battery\r\nin the lid "})
    |> render_submit()

    assert_received {:records, "PATCH", "/equipment/13",
                     %{"notes" => "Spare battery\nin the lid "}}

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")
    lv |> form("#equipment-item-form", form: %{notes: ""}) |> render_submit()
    assert_received {:records, "PATCH", "/equipment/13", %{"notes" => nil}}
  end

  defp labels(html) do
    html
    |> Floki.parse_document!()
    |> Floki.find("#equipment-item-form label")
    |> Enum.map(fn label -> label |> Floki.text() |> String.trim() end)
  end

  test "a name is needed, and a new place needs its name", %{conn: conn, team: team} do
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new")
    lv |> form("#equipment-item-form", form: %{place: "new"}) |> render_change()

    html =
      lv
      |> form("#equipment-item-form", form: %{title: "", place: "new", new_place: ""})
      |> render_submit()

    assert html =~ "Enter a name."
    assert html =~ "Enter the new place."
  end

  test "Add item refuses a barcode another item has, as it's typed and on save (#1224 DW3)",
       %{conn: conn, team: team} do
    stub()
    records_item(team, %{title: "Radio 4", barcode: "CR-0101", status: "retired"})
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new")

    html = lv |> form("#equipment-item-form", form: %{barcode: " cr-0101"}) |> render_change()
    assert html =~ "Radio 4 has this barcode."

    html =
      lv
      |> form("#equipment-item-form",
        form: %{title: "Radio 5", d4h_kind_id: "7", barcode: "cr-0101"}
      )
      |> render_submit()

    assert html =~ "Radio 4 has this barcode."
    refute_received {:records, "POST", "/equipment", _body}
  end

  test "Add item takes a reserved code, and Change item keeps the item's own (#1224 DW3)",
       %{conn: conn, team: team} do
    stub()
    item = records_item(team, %{title: "Radio 4", barcode: "CR-0101", d4h_equipment_id: 30})
    run = Repo.insert!(%EquipmentLabelRun{team_id: team.id, prefix: "CR-", first_number: "0102"})

    Repo.insert!(%EquipmentLabel{
      team_id: team.id,
      equipment_label_run_id: run.id,
      code: "CR-0102",
      code_key: "cr-0102"
    })

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new")

    lv
    |> form("#equipment-item-form",
      form: %{title: "Radio 5", d4h_kind_id: "7", barcode: "CR-0102"}
    )
    |> render_submit()

    assert_received {:records, "POST", "/equipment", %{"barcode" => "CR-0102"}}

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")
    lv |> form("#equipment-item-form", form: %{barcode: "cr-0101"}) |> render_submit()

    assert_received {:records, "PATCH", "/equipment/30", %{"barcode" => "cr-0101"}}
  end

  test "a change sends only what changed, and an item cannot go inside itself",
       %{conn: conn, team: team} do
    stub()
    truck = records_item(team, %{title: "RESCUE 1", d4h_equipment_id: 10})

    drawer =
      records_item(team, %{title: "Drawer", d4h_equipment_id: 11, d4h_container_id: 10})

    {:ok, page, _html} = live(conn, ~p"/teams/#{team}/equipment/#{drawer.id}")
    assert has_element?(page, "#item-actions #item-edit", "Change item")
    assert has_element?(page, "#item-actions #item-delete", "Delete item")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{truck.id}/edit")

    assert has_element?(
             lv,
             ~s|#equipment-item-cancel[href="#{~p"/teams/#{team}/equipment/#{truck.id}"}"]|
           )

    refute has_element?(lv, ~s(#form_place option[value="Equipment:11"]))
    refute has_element?(lv, ~s(#form_place option[value="Equipment:10"]))
    refute has_element?(lv, "#equipment-item-save-another")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{drawer.id}/edit")
    assert has_element?(lv, ~s(#form_place option[value="Equipment:10"][selected]))

    lv
    |> form("#equipment-item-form", form: %{status: "lost", place: "Team"})
    |> render_submit()

    assert_received {:records, "PATCH", "/equipment/11", body}

    assert body == %{
             "status" => "LOST",
             "location" => %{"resourceType" => "Team", "id" => team.d4h_team_id}
           }
  end

  test "Where it is past 12 places is a combobox that keeps its pick, and saves it",
       %{conn: conn, team: team} do
    stub()
    for n <- 1..12, do: records_item(team, %{title: "Bin #{n}", d4h_equipment_id: 100 + n})
    item = records_item(team, %{title: "Rope", d4h_equipment_id: 99, d4h_container_id: 101})

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")

    assert has_element?(lv, "#form_place-combobox[data-keep-pick]:not([data-clearable])")
    refute has_element?(lv, ~s(#form_place-select option[value=""]))
    assert has_element?(lv, ~s(#form_place-select option[value="Equipment:101"][selected]))

    assert has_element?(
             lv,
             ~s(#form_place-select option[value="Equipment:112"][data-hint="Radio"])
           )

    lv
    |> form("#equipment-item-form", form: %{place: "Equipment:112"})
    |> render_submit()

    assert_received {:records, "PATCH", "/equipment/99", body}
    assert body == %{"location" => %{"resourceType" => "Equipment", "id" => 112}}
  end

  test "Brand and Model follow Type, and a model needs its brand (#1142)",
       %{conn: conn, team: team} do
    {:ok, lv, html} = live(conn, ~p"/teams/#{team}/equipment/new")

    assert ["Type", "Status", "Category", "Brand (optional)", "Model (optional)" | _rest] =
             html |> labels() |> Enum.drop_while(&(&1 != "Type"))

    html =
      lv
      |> form("#equipment-item-form", form: %{title: "Radio 1", model: "APX 900"})
      |> render_submit()

    assert html =~ "Enter the model&#39;s brand."
  end

  defp brand_reply("POST", "/equipment-models", body), do: {200, Map.put(body, "id", 9)}

  defp brand_reply("PATCH", "/equipment/" <> id, _body) do
    {200,
     %{
       "id" => String.to_integer(id),
       "ref" => "Radio 1",
       "brand" => %{"id" => 7, "resourceType" => "EquipmentBrand", "title" => "Motorola"},
       "model" => %{"id" => 9, "resourceType" => "EquipmentModel", "title" => "APX 900"}
     }}
  end

  test "a brand typed in another case is History's in Records' spelling (#1142)",
       %{conn: conn, team: team} do
    item =
      records_item(team, %{d4h_equipment_id: 40, brand: "Kenwood", model: "NX-5300"})

    RecordsStub.stub(&brand_reply/3, %{
      "/equipment-brands" => [%{"id" => 7, "title" => "Motorola"}]
    })

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")

    lv
    |> form("#equipment-item-form", form: %{brand: "motorola", model: "APX 900"})
    |> render_submit()

    [row] = Repo.all(ChangeSetRow)
    assert row.status == :applied
    assert row.new_value == %{"brand" => "Motorola", "model" => "APX 900"}

    {:ok, history, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/history")
    assert has_element?(history, "#item-history", "Brand changed from Kenwood to Motorola")
    assert has_element?(history, "#item-history", "Model changed from NX-5300 to APX 900")
  end

  test "an item is deleted", %{conn: conn, team: team} do
    stub()
    item = records_item(team, %{d4h_equipment_id: 12})

    {:ok, page, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}")
    link = page |> element("#item-delete") |> render()
    assert link =~ ~s(data-confirm-button="Delete item")
    # The dialog's button is red though the link isn't a red button.
    assert link =~ "data-confirm-danger"
    page |> element("#item-delete") |> render_click()
    assert_received {:records, "DELETE", "/equipment/12", nil}
  end

  test "a Records team's activity has an equipment section", %{conn: conn, team: team} do
    {:ok, lv, _html} =
      live(conn, ~p"/teams/#{team}/activities/#{activity_fixture(team).id}/equipment")

    assert has_element?(lv, "#activity-equipment-add")
  end

  test "Status never offers Retired, and a save that sends it is refused (#1149)",
       %{conn: conn, team: team} do
    stub()
    item = records_item(team, %{d4h_equipment_id: 14})

    for path <- [~p"/teams/#{team}/equipment/new", ~p"/teams/#{team}/equipment/#{item.id}/edit"] do
      {:ok, lv, _html} = live(conn, path)
      assert has_element?(lv, ~s(#form_status option[value="lost"]))
      refute has_element?(lv, ~s(#form_status option[value="retired"]))
    end

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")
    html = render_submit(lv, "save", %{"form" => %{"status" => "retired", "barcode" => "R1"}})
    assert html =~ "Choose a status from the list."
    refute_received {:records, _method, _path, _body}
    assert Repo.all(ChangeSetRow) == []
  end

  test "Add item reads nothing first (#1149)", %{conn: conn, team: team} do
    test = self()

    Req.Test.stub(App.Adapter.D4H, fn
      %{method: "GET"} = conn ->
        send(test, {:read, String.replace(conn.request_path, ~r{^/v3/team/\d+}, "")})
        Req.Test.json(conn, %{"results" => [], "totalSize" => 0, "page" => 0})

      conn ->
        Req.Test.json(conn, %{"id" => 99, "ref" => "GPS", "type" => "EQUIPMENT"})
    end)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new")

    lv
    |> form("#equipment-item-form",
      form: %{title: "GPS", item_type: "equipment", d4h_kind_id: "7"}
    )
    |> render_submit()

    assert [%ChangeSetRow{action: :create_equipment_item, status: :applied}] =
             Repo.all(ChangeSetRow)

    refute_received {:read, "/equipment/" <> _id}
  end

  test "a form opened before the item was retired sends only what was changed (#1149)",
       %{conn: conn, team: team} do
    RecordsStub.stub(&reply/3, %{"/equipment/16" => %{"id" => 16, "status" => "RETIRED"}})

    item =
      records_item(team, %{
        d4h_equipment_id: 16,
        d4h_location_id: 3,
        location_title: "Yard"
      })

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")

    item
    |> Ecto.Changeset.change(status: "retired", d4h_location_id: nil, location_title: nil)
    |> Repo.update!()

    lv
    |> form("#equipment-item-form", form: %{status: "lost", barcode: "R3"})
    |> render_submit()

    assert_received {:records, "PATCH", "/equipment/16", body}
    assert body == %{"barcode" => "R3"}
  end

  test "a Records team's retired item has no Status, and saving it never changes it (#1149)",
       %{conn: conn, team: team} do
    stub()
    item = records_item(team, %{d4h_equipment_id: 15, status: "retired"})
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")
    refute has_element?(lv, "#form_status")

    render_submit(lv, "save", %{"form" => %{"status" => "lost", "barcode" => "R2"}})

    assert_received {:records, "PATCH", "/equipment/15", body}
    assert body == %{"barcode" => "R2"}
  end

  defp field_values(lv) do
    doc = lv |> render() |> Floki.parse_document!()

    ~w(title item_type status d4h_kind_id brand model place new_place barcode serial expires_on notes)
    |> Map.new(&{&1, field_value(doc, "#form_#{&1}")})
    |> Map.reject(fn {_field, value} -> value == :none end)
  end

  # A combobox's box keeps what was typed in the browser (phx-update="ignore"), so its
  # value from the server is the hidden select's.
  defp field_value(doc, selector) do
    case Floki.find(doc, selector <> "-select") do
      [] ->
        input_value(doc, selector)

      _select ->
        doc
        |> Floki.find(selector <> "-select option[selected]")
        |> Floki.attribute("value")
        |> List.first()
    end
  end

  defp input_value(doc, selector) do
    case Floki.find(doc, selector) do
      [{"select", _attrs, _options}] ->
        doc
        |> Floki.find(selector <> " option[selected]")
        |> Floki.attribute("value")
        |> List.first()

      [{"textarea", _attrs, _text} = box] ->
        box |> Floki.text() |> String.trim()

      [input | _] ->
        input |> Floki.attribute("value") |> List.first() |> Kernel.||("")

      [] ->
        :none
    end
  end

  # A browser's Brand and Model boxes keep their text after a save (phx-update="ignore"),
  # and the test's copy of the page keeps them as first rendered, so they're sent here.
  defp browser(params), do: Map.merge(%{brand: "Black Diamond", model: "Half Dome"}, params)

  @helmet %{
    title: "Helmet 11",
    item_type: "equipment",
    status: "unserviceable",
    d4h_kind_id: "7",
    brand: "Black Diamond",
    model: "Half Dome",
    place: "EquipmentLocation:875",
    barcode: "H11",
    serial: "S11",
    expires_on: "2030-01-01",
    notes: "Scratched"
  }

  @next_helmet %{
    "title" => "Helmet 12",
    "item_type" => "equipment",
    "status" => "unserviceable",
    "d4h_kind_id" => "7",
    "brand" => "Black Diamond",
    "model" => "Half Dome",
    "place" => "EquipmentLocation:875",
    "barcode" => "",
    "serial" => "",
    "expires_on" => "2030-01-01",
    "notes" => ""
  }

  describe "Add and start another (#1193)" do
    setup %{team: team} do
      equipment_item_fixture(team, %{
        d4h_location_id: 875,
        location_title: "Hall",
        brand: "Black Diamond",
        model: "Half Dome"
      })

      :ok
    end

    test "adds the item once, stays, and opens the next form with the shared details",
         %{conn: conn, team: team} do
      stub()
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new")
      assert has_element?(lv, "#equipment-item-save-another", "Add and start another")

      lv
      |> form("#equipment-item-form", form: @helmet)
      |> put_submitter("#equipment-item-save-another")
      |> render_submit()

      assert_received {:records, "POST", "/equipment", %{"ref" => "Helmet 11"}}
      refute_received {:records, "POST", "/equipment", _body}
      assert has_element?(lv, "#flash-info .toast-title", "Added Helmet 11.")
      assert has_element?(lv, "#flash-info .toast-sub", "Add the next one.")
      assert_push_event(lv, "focus-field", %{id: "form_barcode"})

      assert field_values(lv) == @next_helmet

      lv |> form("#equipment-item-form", form: browser(%{serial: "S12"})) |> render_change()
      assert field_values(lv) == %{@next_helmet | "serial" => "S12"}
    end

    test "a new place is found by its name on the next save, not added twice",
         %{conn: conn, team: team} do
      stub()
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new")
      lv |> form("#equipment-item-form", form: %{place: "new"}) |> render_change()

      lv
      |> form("#equipment-item-form",
        form: %{title: "Helmet 11", d4h_kind_id: "7", place: "new", new_place: "Hall"}
      )
      |> put_submitter("#equipment-item-save-another")
      |> render_submit()

      assert_received {:records, "POST", "/equipment-locations", %{"title" => "Hall"}}
      assert %{"place" => "new", "new_place" => "Hall"} = field_values(lv)

      RecordsStub.stub(&reply/3, %{"/equipment-locations" => [%{"id" => 5, "title" => "Hall"}]})
      lv |> form("#equipment-item-form", form: %{barcode: "H12"}) |> render_submit()

      refute_received {:records, "POST", "/equipment-locations", _body}
      assert_received {:records, "POST", "/equipment", %{"ref" => "Helmet 12"} = body}
      assert body["location"] == %{"resourceType" => "EquipmentLocation", "id" => 5}
    end

    test "a new place doesn't come back after an item added to the team",
         %{conn: conn, team: team} do
      stub()
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new")
      lv |> form("#equipment-item-form", form: %{place: "new"}) |> render_change()

      lv
      |> form("#equipment-item-form",
        form: %{title: "Helmet 11", d4h_kind_id: "7", place: "new", new_place: "Hall"}
      )
      |> put_submitter("#equipment-item-save-another")
      |> render_submit()

      lv
      |> form("#equipment-item-form", form: %{place: "Team"})
      |> put_submitter("#equipment-item-save-another")
      |> render_submit()

      assert_received {:records, "POST", "/equipment", %{"ref" => "Helmet 12"}}
      lv |> form("#equipment-item-form", form: %{place: "new"}) |> render_change()
      assert %{"title" => "Helmet 13", "place" => "new", "new_place" => ""} = field_values(lv)
    end

    test "with no name, shows the error, sends nothing, and keeps what was typed",
         %{conn: conn, team: team} do
      stub()
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new")

      html =
        lv
        |> form("#equipment-item-form", form: %{@helmet | title: ""})
        |> put_submitter("#equipment-item-save-another")
        |> render_submit()

      assert html =~ "Enter a name."
      refute_received {:records, "POST", _path, _body}
      assert %{"title" => "", "barcode" => "H11", "serial" => "S11"} = field_values(lv)
    end
  end

  describe "on a D4H team" do
    setup %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture(%{team: %{d4h_access_key: "d4h_key"}})
      %{conn: log_in_user(conn, user), team: team}
    end

    test "Change item has only status, barcode, and notes", %{conn: conn, team: team} do
      item = equipment_item_fixture(team, %{d4h_equipment_id: 20})

      {:ok, page, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}")
      assert has_element?(page, "#item-actions #item-edit", "Change item")

      {:ok, lv, html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")
      assert has_element?(lv, "#form_status")
      assert labels(html) == ["Status", "Barcode (optional)", "Notes (optional)"]
      refute has_element?(lv, ~s(#form_status option[value="retired"]))
      refute has_element?(lv, "#equipment-item-save-another")
      refute has_element?(lv, "#form_title")
      refute has_element?(lv, "#form_place")
      refute has_element?(lv, "#form_serial")
      refute has_element?(lv, "#form_expires_on")
      refute has_element?(lv, "#form_brand")
      refute has_element?(lv, "#form_model")

      assert has_element?(
               lv,
               "#equipment-item-elsewhere",
               "Name, type, place, brand, model, serial number, and expiry change in D4H."
             )
    end

    test "saving sends D4H only the status and barcode that changed",
         %{conn: conn, team: team} do
      stub()
      item = equipment_item_fixture(team, %{d4h_equipment_id: 21, barcode: "OLD"})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")

      lv
      |> form("#equipment-item-form", form: %{status: "unserviceable", barcode: "NEW"})
      |> render_submit()

      assert_received {:records, "PATCH", "/equipment/21", body}
      assert body == %{"status" => "UNSERVICEABLE", "barcode" => "NEW"}

      [row] = Repo.all(ChangeSetRow)
      assert {row.action, row.status} == {:update_equipment_item, :applied}
    end

    test "Change item refuses a barcode another item has (#1224 DW3)", %{conn: conn, team: team} do
      stub()
      equipment_item_fixture(team, %{title: "Radio 4", barcode: "1042", status: "lost"})
      item = equipment_item_fixture(team, %{d4h_equipment_id: 22, barcode: "OLD"})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")

      html = lv |> form("#equipment-item-form", form: %{barcode: "1042"}) |> render_submit()

      assert html =~ "Radio 4 has this barcode."
      refute_received {:records, "PATCH", _path, _body}
    end

    test "a barcode change saves on an item with a model and no brand (#1142)",
         %{conn: conn, team: team} do
      stub()
      item = equipment_item_fixture(team, %{d4h_equipment_id: 23, model: "APX 900"})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")

      lv |> form("#equipment-item-form", form: %{barcode: "R7"}) |> render_submit()

      assert_received {:records, "PATCH", "/equipment/23", body}
      assert body == %{"barcode" => "R7"}
    end

    test "Change item with only notes changed sends only notes, and an emptied box null (#1149)",
         %{conn: conn, team: team} do
      stub()
      item = equipment_item_fixture(team, %{d4h_equipment_id: 24, barcode: "R1"})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")
      lv |> form("#equipment-item-form", form: %{notes: "Dented"}) |> render_submit()

      assert_received {:records, "PATCH", "/equipment/24", body}
      assert body == %{"notes" => "Dented"}

      [row] = Repo.all(ChangeSetRow)
      assert row.new_value == %{"notes" => "Dented"}
      assert ApplyEdit.d4h_takes?(row)

      item |> Ecto.Changeset.change(notes: "Dented") |> Repo.update!()
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")
      lv |> form("#equipment-item-form", form: %{notes: ""}) |> render_submit()

      assert_received {:records, "PATCH", "/equipment/24", body}
      assert body == %{"notes" => nil}
    end

    test "Change item saves with a category the copy doesn't have (#1149)",
         %{conn: conn, team: team} do
      stub()
      item = equipment_item_fixture(team, %{d4h_equipment_id: 26, d4h_kind_id: 404})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")
      lv |> form("#equipment-item-form", form: %{notes: "Dented"}) |> render_submit()

      assert_received {:records, "PATCH", "/equipment/26", %{"notes" => "Dented"}}
    end

    test "Delete item sends D4H's delete (#1149)", %{conn: conn, team: team} do
      stub()
      item = equipment_item_fixture(team, %{d4h_equipment_id: 25})

      {:ok, page, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}")

      assert page |> element("#item-delete") |> render() =~
               "Its activities lose it too. To keep its history, retire it instead."

      page |> element("#item-delete") |> render_click()
      assert_received {:records, "DELETE", "/equipment/25", nil}

      assert [%ChangeSetRow{action: :delete_equipment_item, status: :applied}] =
               Repo.all(ChangeSetRow)
    end

    defp radio_kind(team) do
      Repo.insert!(%EquipmentKind{
        team_id: team.id,
        d4h_kind_id: 12,
        title: "Radio",
        item_type: "equipment",
        d4h_category_id: 3
      })
    end

    test "Add item asks for a category and sends nothing without one (#1149)",
         %{conn: conn, team: team} do
      stub()
      radio_kind(team)

      {:ok, list, _html} = live(conn, ~p"/teams/#{team}/equipment")
      assert has_element?(list, "#equipment-add", "Add item")

      {:ok, lv, html} = live(conn, ~p"/teams/#{team}/equipment/new")

      assert has_element?(
               lv,
               "#equipment-item-elsewhere",
               "D4H takes changes to status, barcode, and notes later. Change the rest in D4H."
             )

      assert labels(html) == [
               "Name",
               "Category",
               "Brand (optional)",
               "Model (optional)",
               "Where it is",
               "Barcode (optional)",
               "Serial number (optional)",
               "Expires (optional)",
               "Notes (optional)"
             ]

      assert html =~ "Its type and costs come from the category, as in D4H."
      assert has_element?(lv, ~s(#form_d4h_kind_id option[value="12"]), "Radio")

      html = lv |> form("#equipment-item-form", form: %{title: "Radio 1"}) |> render_submit()
      assert html =~ "Choose a category."
      refute_received {:records, "POST", _path, _body}
    end

    test "Add item with a name and a category sends only those (#1149)",
         %{conn: conn, team: team} do
      stub()
      radio_kind(team)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new")

      lv
      |> form("#equipment-item-form", form: %{title: "Radio 1", d4h_kind_id: "12"})
      |> render_submit()

      assert_received {:records, "POST", "/equipment", body}
      assert body == %{"ref" => "Radio 1", "kindId" => 12, "categoryId" => 3}

      [row] = Repo.all(ChangeSetRow)
      assert {row.action, row.status} == {:create_equipment_item, :applied}
      assert row.new_value["kind"] == "Radio"
    end

    defp add_reply("POST", "/equipment-models", body), do: {200, Map.put(body, "id", 9)}
    defp add_reply("POST", "/equipment-brands", body), do: {200, Map.put(body, "id", 7)}
    defp add_reply(_method, _path, body), do: {200, Map.merge(%{"id" => 99}, body)}

    test "Add item with every field sends each, and never a type or status (#1149)",
         %{conn: conn, team: team} do
      radio_kind(team)

      RecordsStub.stub(&add_reply/3, %{
        "/equipment-locations" => [%{"id" => 875, "title" => "Hall"}]
      })

      equipment_item_fixture(team, %{d4h_location_id: 875, location_title: "Hall"})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new")

      lv
      |> form("#equipment-item-form",
        form: %{
          title: "Radio 1",
          d4h_kind_id: "12",
          brand: "Motorola",
          model: "APX 900",
          place: "EquipmentLocation:875",
          barcode: "R1",
          serial: "S1",
          expires_on: "2027-01-01",
          notes: "Spare battery"
        }
      )
      |> render_submit()

      assert_received {:records, "POST", "/equipment", body}

      assert body == %{
               "ref" => "Radio 1",
               "kindId" => 12,
               "categoryId" => 3,
               "brandId" => 7,
               "modelId" => 9,
               "location" => %{"resourceType" => "EquipmentLocation", "id" => 875},
               "barcode" => "R1",
               "serial" => "S1",
               "dateExpires" => "2027-01-01T07:00:00Z",
               "notes" => "Spare battery"
             }
    end

    test "Add and start another adds the item, and the next save keeps the shared details (#1193)",
         %{conn: conn, team: team} do
      radio_kind(team)

      RecordsStub.stub(&add_reply/3, %{
        "/equipment-locations" => [%{"id" => 875, "title" => "Hall"}]
      })

      equipment_item_fixture(team, %{
        d4h_location_id: 875,
        location_title: "Hall",
        brand: "Black Diamond",
        model: "Half Dome"
      })

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new")

      lv
      |> form("#equipment-item-form",
        form: @helmet |> Map.drop([:item_type, :status]) |> Map.put(:d4h_kind_id, "12")
      )
      |> put_submitter("#equipment-item-save-another")
      |> render_submit()

      assert_received {:records, "POST", "/equipment", %{"ref" => "Helmet 11"}}
      refute_received {:records, "POST", "/equipment", _body}
      assert has_element?(lv, "#flash-info .toast-title", "Added Helmet 11.")
      assert has_element?(lv, "#flash-info .toast-sub", "Add the next one.")
      assert_push_event(lv, "focus-field", %{id: "form_barcode"})

      assert field_values(lv) == %{
               "title" => "Helmet 12",
               "d4h_kind_id" => "12",
               "brand" => "Black Diamond",
               "model" => "Half Dome",
               "place" => "EquipmentLocation:875",
               "barcode" => "",
               "serial" => "",
               "expires_on" => "2030-01-01",
               "notes" => ""
             }

      lv |> form("#equipment-item-form", form: browser(%{barcode: "H12"})) |> render_submit()

      assert_received {:records, "POST", "/equipment", body}

      assert body == %{
               "ref" => "Helmet 12",
               "kindId" => 12,
               "categoryId" => 3,
               "brandId" => 7,
               "modelId" => 9,
               "location" => %{"resourceType" => "EquipmentLocation", "id" => 875},
               "barcode" => "H12",
               "dateExpires" => "2030-01-01T07:00:00Z"
             }
    end

    test "Add item with a brand and no model sends no model (#1149)", %{conn: conn, team: team} do
      radio_kind(team)
      RecordsStub.stub(&add_reply/3)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new")

      lv
      |> form("#equipment-item-form",
        form: %{title: "Radio 1", d4h_kind_id: "12", brand: "Motorola"}
      )
      |> render_submit()

      assert_received {:records, "POST", "/equipment", body}
      assert body == %{"ref" => "Radio 1", "kindId" => 12, "categoryId" => 3, "brandId" => 7}
    end

    test "a form opened before the item was retired sends no status (#1149)",
         %{conn: conn, team: team} do
      RecordsStub.stub(&reply/3, %{"/equipment/27" => %{"id" => 27, "status" => "RETIRED"}})
      item = equipment_item_fixture(team, %{d4h_equipment_id: 27})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")

      item |> Ecto.Changeset.change(status: "retired") |> Repo.update!()

      lv
      |> form("#equipment-item-form", form: %{status: "lost", barcode: "R4"})
      |> render_submit()

      assert_received {:records, "PATCH", "/equipment/27", body}
      assert body == %{"barcode" => "R4"}
    end

    test "a status save reads the item first, and leaves the status out when the service has it retired (#1149)",
         %{conn: conn, team: team} do
      RecordsStub.stub(
        fn _method, _path, body -> {200, Map.merge(%{"id" => 28, "ref" => "GPS"}, body)} end,
        %{"/equipment/28" => %{"id" => 28, "status" => "RETIRED"}}
      )

      item = equipment_item_fixture(team, %{d4h_equipment_id: 28, barcode: "OLD"})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")

      lv
      |> form("#equipment-item-form", form: %{status: "lost", barcode: "R5"})
      |> render_submit()

      assert_received {:records, "PATCH", "/equipment/28", body}
      assert body == %{"barcode" => "R5"}

      [row] = Repo.all(ChangeSetRow)
      assert {row.old_value, row.new_value} == {%{"barcode" => "OLD"}, %{"barcode" => "R5"}}

      {:ok, history, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/history")
      assert has_element?(history, "#item-history", "Barcode changed from OLD to R5")
      refute has_element?(history, "#item-history", "Status")

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")
      lv |> form("#equipment-item-form", form: %{status: "lost"}) |> render_submit()

      refute_received {:records, _method, _path, _body}
      assert Repo.aggregate(ChangeSetRow, :count) == 1
    end

    test "a status save the service can't read for sends nothing", %{conn: conn, team: team} do
      Req.Test.stub(App.Adapter.D4H, fn conn -> Plug.Conn.send_resp(conn, 503, "") end)
      item = equipment_item_fixture(team, %{d4h_equipment_id: 29})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")

      lv |> form("#equipment-item-form", form: %{status: "lost"}) |> render_submit()

      assert has_element?(lv, ".toast-error", "D4H did not answer. Try again.")
      assert Repo.all(ChangeSetRow) == []
    end

    test "a retired item's status stays as D4H has it", %{conn: conn, team: team} do
      stub()
      item = equipment_item_fixture(team, %{d4h_equipment_id: 22, status: "retired"})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")
      refute has_element?(lv, "#form_status")

      lv |> form("#equipment-item-form", form: %{barcode: "R9"}) |> render_submit()

      assert_received {:records, "PATCH", "/equipment/22", body}
      assert body == %{"barcode" => "R9"}
    end
  end
end
