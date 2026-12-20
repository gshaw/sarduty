defmodule Web.EquipmentLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.Activity
  alias App.Model.ChangeSet
  alias App.Model.EquipmentUsage
  alias App.Model.Template
  alias App.Repo

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture(%{team: %{d4h_access_key: "team-key"}})
    truck = equipment_item_fixture(team, %{title: "SOUTH FRASER 2", item_type: "vehicle"})

    radio =
      equipment_item_fixture(team, %{title: "Radio 7", d4h_container_id: truck.d4h_equipment_id})

    phone = equipment_item_fixture(team, %{title: "Cell phone", location_title: "Costing"})
    %{conn: log_in_user(conn, user), team: team, truck: truck, radio: radio, phone: phone}
  end

  test "every tile lists its items by place, open when the list is short", ctx do
    lost = equipment_item_fixture(ctx.team, %{title: "Gone rope", status: "lost"})
    lost_too = equipment_item_fixture(ctx.team, %{status: "lost", location_title: "Costing"})

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment")
    assert has_element?(lv, "#equipment-items-place-yard #item-#{ctx.radio.id}", "Radio 7")
    assert has_element?(lv, "#equipment-items-place-costing #item-#{ctx.phone.id}")
    refute has_element?(lv, "#equipment-items tbody.is-collapsed")

    lv |> element("#equipment-view-lost") |> render_click()
    assert has_element?(lv, "#equipment-items-place-yard #item-#{lost.id}")
    assert has_element?(lv, "#equipment-items-place-costing #item-#{lost_too.id}")
    refute has_element?(lv, "#equipment-items tbody.is-collapsed")
  end

  test "a long list opens collapsed, and a search or a filter opens it", ctx do
    for n <- 1..50, do: equipment_item_fixture(ctx.team, %{title: "Vest #{n}"})

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment")
    assert has_element?(lv, "#equipment-items-place-yard.is-collapsed th", "Yard · 52")
    assert has_element?(lv, "#equipment-items-place-costing.is-collapsed th", "Costing · 1")
    assert has_element?(lv, ~s{#equipment-items[data-collapsed="true"]})
    refute has_element?(lv, ~s{.table-group-toggle[aria-expanded="true"]})
    assert has_element?(lv, ~s{[data-collapse-all][data-all-collapsed="true"]})

    for params <- [%{q: "e"}, %{q: "", category: "Radio"}] do
      lv |> form("#equipment-filter", form: params) |> render_change()
      assert has_element?(lv, "#equipment-items-place-yard th", "Yard · 5")
      refute has_element?(lv, "#equipment-items tbody.is-collapsed")
      assert has_element?(lv, ~s{[data-collapse-all][data-all-collapsed="false"]})
    end
  end

  test "the equipment page searches every place", ctx do
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment?show=all")

    assert has_element?(lv, "#equipment-items-place-yard #item-#{ctx.radio.id}", "Radio 7")
    assert has_element?(lv, "#equipment-items-place-yard #item-#{ctx.radio.id}", "SOUTH FRASER 2")
    assert has_element?(lv, "#equipment-items-place-costing #item-#{ctx.phone.id}")
    # One table, a title row per place, so the columns line up.
    assert has_element?(lv, "#equipment-items-place-yard th", "Yard · 2")
    assert has_element?(lv, "#equipment-items-place-costing th", "Costing · 1")

    lv |> form("#equipment-filter", form: %{q: "radio 7"}) |> render_change()
    assert has_element?(lv, "#item-#{ctx.radio.id}")
    refute has_element?(lv, "#item-#{ctx.phone.id}")
  end

  test "each place collapses, with Collapse all, and one place has neither", ctx do
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment?show=all")

    assert has_element?(
             lv,
             ~s{#equipment-items-place-yard th button[aria-controls="equipment-items-place-yard"][aria-expanded="true"]},
             "Yard · 2"
           )

    assert has_element?(lv, ~s{#equipment-filter-summary [data-collapse-all="equipment-items"]})
    refute render(lv) =~ ~r/>\s*false\s*</

    lv |> form("#equipment-filter", form: %{q: "radio 7"}) |> render_change()
    assert has_element?(lv, "#equipment-items-place-yard th", "Yard · 1")
    refute has_element?(lv, ".table-group-toggle")
    refute has_element?(lv, "[data-collapse-all]")
    # The hook stays on, so it isn't mounted a second time when the search widens again.
    assert has_element?(lv, ~s{#equipment-items[phx-hook="TableGroups"]})
  end

  test "Model follows Item, brand first, and the search finds it (#1142)", ctx do
    ctx.radio |> Ecto.Changeset.change(brand: "Motorola", model: "APX 900") |> Repo.update!()
    model_only = equipment_item_fixture(ctx.team, %{title: "Radio 8", model: "NX-5300"})
    brand_only = equipment_item_fixture(ctx.team, %{title: "Radio 9", brand: "Kenwood"})

    {:ok, lv, html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment?show=all")

    headers =
      html
      |> Floki.parse_document!()
      |> Floki.find("thead th")
      |> Enum.map(&Floki.text/1)

    assert headers |> Enum.map(&String.trim/1) |> Enum.take(3) == ["Item", "Model", "Where"]
    assert has_element?(lv, "#item-#{ctx.radio.id} td", "Motorola APX 900")
    assert has_element?(lv, "#item-#{model_only.id} td", "NX-5300")
    refute has_element?(lv, "#item-#{brand_only.id} td", "Kenwood")

    for q <- ["apx", "Motorola APX 900", "motorola"] do
      lv |> form("#equipment-filter", form: %{q: q}) |> render_change()
      assert has_element?(lv, "#item-#{ctx.radio.id}")
      refute has_element?(lv, "#item-#{ctx.phone.id}")
    end

    assert has_element?(lv, ~s{input[placeholder="Name, model, barcode, or serial"]})
  end

  test "Unserviceable and Lost are tiles of their own, and Expires filters across them",
       ctx do
    soon = DateTime.add(DateTime.utc_now(), 10, :day)
    broken = equipment_item_fixture(ctx.team, %{title: "Broken vest", status: "unserviceable"})

    gone =
      equipment_item_fixture(ctx.team, %{title: "Gone rope", status: "lost", expires_at: soon})

    due = equipment_item_fixture(ctx.team, %{title: "Due harness", expires_at: soon})
    old = equipment_item_fixture(ctx.team, %{title: "Old helmet", status: "retired"})

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment?show=all")

    # The setup's three, and the due harness.
    assert has_element?(lv, "#equipment-view-in-service", "4")
    assert has_element?(lv, "#equipment-view-unserviceable", "1")
    assert has_element?(lv, "#equipment-view-lost", "1")
    refute has_element?(lv, "#equipment-view-expiring")
    refute has_element?(lv, "#equipment-view-problems")

    # Mixed statuses: each row's badge says which.
    assert has_element?(lv, "#item-#{broken.id} .badge", "Unserviceable")

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment?show=lost")
    assert has_element?(lv, "#item-#{gone.id}", "Gone rope")
    refute has_element?(lv, "#item-#{gone.id} .badge", "Lost")
    refute has_element?(lv, "#item-#{broken.id}")

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment?show=retired")
    assert has_element?(lv, "#item-#{old.id}", "Old helmet")
    refute has_element?(lv, "#item-#{old.id} .badge", "Retired")

    # In service, the usual tile, with the Expires filter: what to renew.
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment?expires=soon")
    assert has_element?(lv, "#equipment-view-in-service", "1")
    assert has_element?(lv, "#equipment-view-lost", "1")
    assert has_element?(lv, "#item-#{due.id}")
    refute has_element?(lv, "#item-#{gone.id}")
  end

  test "the stat switch counts each part of the place and keeps the search", ctx do
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment?place=Yard&q=radio")

    assert has_element?(lv, "#equipment-view-in-service[aria-current]", "2")
    assert has_element?(lv, "#equipment-view-retired", "0")

    lv |> element("#equipment-view-all") |> render_click()
    path = assert_patch(lv)
    assert path =~ "show=all"
    assert path =~ "q=radio"
    assert has_element?(lv, "#equipment-view-all[aria-current]")
  end

  test "the Where chip removes the place and keeps the search (#350)", ctx do
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment?place=Yard&q=radio")

    assert has_element?(lv, "#equipment-filter .filter-menu.is-on", "Where")
    lv |> element(".filter-bar-chips a", "Yard") |> render_click()

    path = assert_patch(lv)
    assert path =~ "q=radio"
    refute path =~ "place="
    assert has_element?(lv, "#item-#{ctx.radio.id}")
  end

  test "Where takes a member: their items under their name, with no Where column (#490)", ctx do
    sam = member_fixture(ctx.team, %{name: "Sam Rivera"})
    gps = equipment_item_fixture(ctx.team, %{title: "GPS 5", member_id: sam.id})
    equipment_item_fixture(ctx.team, %{title: "Pager 31", member_id: sam.id})
    other = member_fixture(ctx.team, %{name: "Ty Wong"})
    equipment_item_fixture(ctx.team, %{title: "Radio 22", member_id: other.id})

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment?place=member-#{sam.id}")

    assert has_element?(
             lv,
             ~s{#form_place-select option[value="member-#{sam.id}"]},
             "With Sam Rivera"
           )

    assert has_element?(lv, ~s{#form_place-select option[value="With members"]})
    assert has_element?(lv, "#place-sam-rivera h2", ~r/^Sam Rivera$/)
    assert has_element?(lv, "#equipment-sam-rivera-#{gps.id}", "GPS 5")
    refute has_element?(lv, "#place-sam-rivera th", "Where")
    refute has_element?(lv, "#place-with-members")
    refute has_element?(lv, "td", "Radio 22")
  end

  test "Where takes retiring members: a group for each who holds something (#514)", ctx do
    leavers = group_fixture(ctx.team, %{title: "Leavers"})

    team =
      ctx.team
      |> Ecto.Changeset.change(retiring_d4h_group_id: leavers.d4h_group_id)
      |> App.Repo.update!()

    sam = member_fixture(team, %{name: "Sam Rivera"})
    ty = member_fixture(team, %{name: "Ty Wong"})
    staying = member_fixture(team, %{name: "Al Staying"})
    for member <- [sam, ty], do: group_member_fixture(leavers, member)
    kit = equipment_item_fixture(team, %{title: "First aid kit 6", member_id: sam.id})

    splint =
      equipment_item_fixture(team, %{title: "Splint", d4h_container_id: kit.d4h_equipment_id})

    gps = equipment_item_fixture(team, %{title: "GPS 5", member_id: ty.id, status: "retired"})
    equipment_item_fixture(team, %{title: "Radio 22", member_id: staying.id})

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{team}/equipment?place=retiring")

    assert has_element?(
             lv,
             ~s{#form_place-select option[value="retiring"]},
             "With retiring members"
           )

    assert has_element?(lv, "#equipment-holders-member-#{sam.id} th", "Sam Rivera · 2")
    assert has_element?(lv, "#equipment-holders-member-#{sam.id} #item-#{splint.id}", "Splint")
    assert has_element?(lv, "#equipment-holders-member-#{ty.id} #item-#{gps.id}", "GPS 5")
    refute has_element?(lv, "td", "Radio 22")
    assert has_element?(lv, ~s{[data-collapse-all="equipment-holders"]})
  end

  test "With members is one table, a group per member (#514)", ctx do
    sam = member_fixture(ctx.team, %{name: "Sam Rivera"})
    gps = equipment_item_fixture(ctx.team, %{title: "GPS 5", member_id: sam.id})

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment?place=With+members")

    assert has_element?(lv, "#equipment-holders-member-#{sam.id} th", "Sam Rivera · 1")
    assert has_element?(lv, "#equipment-holders-member-#{sam.id} #item-#{gps.id}")
    refute has_element?(lv, "#item-#{ctx.radio.id}")
  end

  test "Where offers retiring members only with a Retiring group", ctx do
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment")
    refute has_element?(lv, ~s{#form_place-select option[value="retiring"]})
  end

  test "the page's groups keep one With members", ctx do
    for name <- ["Sam Rivera", "Ty Wong"] do
      member = member_fixture(ctx.team, %{name: name})
      equipment_item_fixture(ctx.team, %{member_id: member.id, location_title: nil})
    end

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment")

    assert has_element?(lv, "#equipment-items-place-with-members th", "With members · 2")
    refute has_element?(lv, "#equipment-items .table-group-row", "Sam Rivera")
  end

  test "a member of another team, or one who holds nothing, is an unknown place", ctx do
    other_team = team_fixture()
    stranger = member_fixture(other_team)
    equipment_item_fixture(other_team, %{title: "Their radio", member_id: stranger.id})
    idle = member_fixture(ctx.team)

    for member <- [stranger, idle] do
      {:ok, lv, _html} =
        live(ctx.conn, ~p"/teams/#{ctx.team}/equipment?place=member-#{member.id}")

      assert has_element?(lv, "#no-matching-equipment")
      refute has_element?(lv, ~s{#form_place-select option[value="member-#{member.id}"]})
    end
  end

  test "the Equipment tab and Equipment count a kit's contents alike", ctx do
    sam = member_fixture(ctx.team, %{name: "Sam Rivera"})
    kit = equipment_item_fixture(ctx.team, %{title: "First aid kit 6", member_id: sam.id})

    pouch =
      equipment_item_fixture(ctx.team, %{
        title: "Pouch",
        d4h_container_id: kit.d4h_equipment_id,
        location_title: nil
      })

    splint =
      equipment_item_fixture(ctx.team, %{
        title: "Splint",
        d4h_container_id: pouch.d4h_equipment_id,
        location_title: nil
      })

    equipment_item_fixture(ctx.team, %{
      title: "Old gauze",
      status: "retired",
      d4h_container_id: kit.d4h_equipment_id
    })

    for n <- 1..4,
        do: equipment_item_fixture(ctx.team, %{title: "Radio #{n}", member_id: sam.id})

    # Another team's item with the same container id isn't in Sam's kit.
    equipment_item_fixture(team_fixture(), %{
      title: "Stray",
      d4h_container_id: kit.d4h_equipment_id
    })

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members/#{sam.id}/equipment")
    html = lv |> element("#member-equipment-list") |> render()
    assert length(Regex.scan(~r/<tr /, html)) == 8
    assert has_element?(lv, "#member-equipment-list-#{pouch.id}", "First aid kit 6")
    refute has_element?(lv, "td", "Stray")

    # A member place opens on All, so it counts the retired gauze as the tab does.
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment?place=member-#{sam.id}")
    # The tiles are the count, so the table gets no line.
    assert has_element?(lv, "#place-sam-rivera h2", ~r/^Sam Rivera$/)
    refute has_element?(lv, "#place-sam-rivera .table-summary")
    assert has_element?(lv, "#equipment-view-all[aria-current]", "8")
    assert has_element?(lv, "#equipment-view-in-service", "7")
    assert has_element?(lv, "#equipment-view-retired", "1")
    assert has_element?(lv, "td", "Old gauze")
    refute has_element?(lv, "td", "Stray")

    # Where says what each item is inside, without the name the heading already gives.
    assert has_element?(lv, "#place-sam-rivera th", "Where")
    assert has_element?(lv, "#equipment-sam-rivera-#{splint.id}", "First aid kit 6 › Pouch")
    refute has_element?(lv, "#equipment-sam-rivera-#{splint.id}", "Sam Rivera")

    # In service still filters here, and a place picked after it keeps it.
    lv |> element("#equipment-view-in-service") |> render_click()
    assert assert_patch(lv) =~ "show=in-service"
    assert has_element?(lv, "#equipment-view-in-service[aria-current]", "7")
    assert has_element?(lv, "#place-sam-rivera h2", ~r/^Sam Rivera$/)
  end

  test "a scanned barcode opens its item, and an unknown one says so", ctx do
    item = equipment_item_fixture(ctx.team, %{title: "Thermal camera 2", barcode: "SF0119"})
    {:ok, lv, html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment")
    assert html =~ ~r/id="equipment-scanner".*id="equipment-filter"/s
    assert has_element?(lv, "#equipment-scanner [data-scan-start].btn-secondary")
    assert has_element?(lv, "#equipment-add.btn-primary")
    assert Web.MainButtons.problems(html) == []

    lv |> element("#equipment-scanner") |> render_hook("scanned", %{"code" => "SF9999"})
    assert has_element?(lv, "#scan-message", "No item has the barcode SF9999.")

    lv |> element("#equipment-scanner") |> render_hook("scanned", %{"code" => " sf0119 "})
    assert_redirect(lv, ~p"/teams/#{ctx.team}/equipment/#{item.id}")
  end

  test "scanning on an activity adds each item once, and refuses retired ones", ctx do
    activity = activity_fixture(ctx.team, %{title: "Night search"})
    equipment_usage_fixture(activity, ctx.truck)
    camera = equipment_item_fixture(ctx.team, %{title: "Thermal camera 2", barcode: "SF0119"})
    equipment_item_fixture(ctx.team, %{title: "Old rope", barcode: "SF0001", status: "retired"})
    ctx.truck |> Ecto.Changeset.change(barcode: "TRUCK2") |> Repo.update!()

    {:ok, lv, _html} =
      live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{activity.id}/equipment/add")

    scan = &(lv |> element("#equipment-scanner") |> render_hook("scanned", %{"code" => &1}))

    scan.("sf0119")
    assert has_element?(lv, "#scan-message", "Added Thermal camera 2.")
    assert lv |> element("#hours-#{camera.id}") |> render() =~ ~s(value="2")

    assert has_element?(
             lv,
             ~s|#equipment-cancel[href="#{~p"/teams/#{ctx.team}/activities/#{activity.id}"}"]|
           )

    scan.("SF0119")
    assert has_element?(lv, "#scan-message", "already in the list to add")

    scan.("TRUCK2")
    assert has_element?(lv, "#scan-message", "SOUTH FRASER 2 is already on this activity.")

    scan.("SF0001")
    assert has_element?(lv, "#scan-message", "Old rope cannot be added. It is retired.")

    lv |> element("#equipment-scanner") |> render_hook("scan_failed", %{})
    assert has_element?(lv, "#scan-failed")
  end

  # D4H may hold minutes on a vehicle too; its km is what Change edits (#876).
  test "a vehicle's use reads as its km, even with minutes", ctx do
    usage = %EquipmentUsage{equipment_item: ctx.truck, minutes: 300, distance: 47}
    assert Web.ActivityEquipmentLive.amount(usage) == "47 km"
    assert Web.ActivityEquipmentLive.amount(%{usage | distance: nil}) == "5 hours"
  end

  # #876: an item's use follows the operation, sent to D4H as only the field it counts.
  test "Change on an item on the activity sends its new hours or km to D4H", ctx do
    activity = activity_fixture(ctx.team, %{title: "Night search"})
    van = equipment_usage_fixture(activity, ctx.truck, %{minutes: nil, distance: 38})
    phone = equipment_usage_fixture(activity, ctx.phone, %{minutes: 191})
    test_pid = self()

    usage_json = fn usage, item, minutes, meters ->
      %{
        "id" => usage.d4h_equipment_usage_id,
        "activity" => %{"resourceType" => "Incident", "id" => activity.d4h_activity_id},
        "equipment" => %{"id" => item.d4h_equipment_id},
        "duration" => minutes,
        "distance" => meters
      }
    end

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      case conn.method do
        "PATCH" ->
          send(test_pid, {:d4h_write, conn.request_path, Jason.decode!(body)})
          Req.Test.json(conn, %{})

        "GET" ->
          Req.Test.json(conn, %{
            "results" => [
              usage_json.(van, ctx.truck, 0, 52_000),
              usage_json.(phone, ctx.phone, 191, nil)
            ],
            "totalSize" => 2
          })
      end
    end)

    # The Equipment tab's Change opens Add equipment with the row's box open.
    {:ok, tab, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{activity.id}/equipment")

    {:ok, lv, _html} =
      tab
      |> element("#activity-equipment-change-#{van.id}")
      |> render_click()
      |> follow_redirect(ctx.conn)

    assert lv |> element("#usage-km-#{van.id}") |> render() =~ ~s(value="38")
    refute has_element?(lv, "#usage-hours-#{van.id}")

    lv |> form("#usage-change-form", %{"km" => "52"}) |> render_submit()

    assert_received {:d4h_write, path, json}
    assert String.ends_with?(path, "/equipment-usages/#{van.d4h_equipment_usage_id}")
    assert json == %{"distance" => 52_000}
    assert Repo.get!(EquipmentUsage, van.id).distance == 52
    assert has_element?(lv, "#usage-#{van.id}", "52 km")
    refute has_element?(lv, "#usage-change-form")

    [set] = ChangeSet |> Repo.all() |> Repo.preload(:rows)
    assert [%{action: :update_equipment_usage, status: :applied}] = set.rows

    # Hours read as typed; a box that doesn't read sends nothing.
    lv |> element("#usage-change-#{phone.id}") |> render_click()
    assert lv |> element("#usage-hours-#{phone.id}") |> render() =~ ~s(value="3h 11m")
    lv |> form("#usage-change-form", %{"hours" => "soon"}) |> render_submit()
    refute_received {:d4h_write, _path, _json}
    assert render(lv) =~ "Type the hours like 45m, 2h, or 2.5h."

    lv |> element("#usage-cancel-#{phone.id}") |> render_click()
    refute has_element?(lv, "#usage-change-form")
  end

  test "an item's page lists what is inside it and its activities", ctx do
    activity = activity_fixture(ctx.team, %{title: "Night search"})
    equipment_usage_fixture(activity, ctx.truck)

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment/#{ctx.truck.id}")

    assert has_element?(lv, "#item-contents", "Radio 7")
    assert has_element?(lv, "#item-usages", "Night search")
  end

  test "Where links the item it's inside and who has it", ctx do
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment/#{ctx.radio.id}")
    truck = ~p"/teams/#{ctx.team}/equipment/#{ctx.truck.id}"
    assert has_element?(lv, ~s|#item-where a[href="#{truck}"]|, ctx.truck.title)
    assert has_element?(lv, "#item-where", " › #{ctx.truck.title}")

    sam = member_fixture(ctx.team, %{name: "Sam Rivera"})
    gps = equipment_item_fixture(ctx.team, %{title: "GPS 5", member_id: sam.id})
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment/#{gps.id}")
    assert has_element?(lv, "#item-where", "With Sam Rivera")
    sam_page = ~p"/teams/#{ctx.team}/members/#{sam.id}"
    assert has_element?(lv, ~s|#item-where a[href="#{sam_page}"]|, "Sam Rivera")
  end

  test "a template is added with a name and kind, then lands on its page", ctx do
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/templates/new")
    assert has_element?(lv, ~s|#template-cancel[href="#{~p"/teams/#{ctx.team}/templates"}"]|)
    refute has_element?(lv, "#item-search-form")

    {:ok, _lv, html} =
      lv
      |> form("#template-form", template: %{title: "Truck 2", activity_kind: "exercise"})
      |> render_submit()
      |> follow_redirect(ctx.conn)

    assert html =~ "Saved the Truck 2 template."
    template = Repo.get_by!(Template, team_id: ctx.team.id)
    assert {template.title, template.activity_kind} == {"Truck 2", "exercise"}
  end

  test "Change items saves a template's items and hours", ctx do
    template = template_fixture(ctx.team, "Truck 2")
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/templates/#{template.id}/items/edit")
    assert has_element?(lv, "h1", "Change items for Truck 2")

    lv |> form("#item-search-form", %{q: "radio"}) |> render_change()
    lv |> element("#item-add-#{ctx.radio.id}") |> render_click()
    lv |> form("#item-search-form", %{q: "south"}) |> render_change()
    lv |> element("#item-add-#{ctx.truck.id}") |> render_click()

    assert has_element?(lv, "#hours-#{ctx.radio.id}")
    refute has_element?(lv, "#hours-#{ctx.truck.id}")

    lv |> form("#template-form", hours: %{"#{ctx.radio.id}" => "2.5"}) |> render_submit()
    assert_redirect(lv, ~p"/teams/#{ctx.team}/templates/#{template.id}")

    template = Template |> Repo.get!(template.id) |> Repo.preload(:template_items)
    assert template.title == "Truck 2"

    assert template.template_items |> Enum.map(&{&1.equipment_item_id, &1.minutes}) |> Enum.sort() ==
             Enum.sort([{ctx.radio.id, 150}, {ctx.truck.id, 0}])
  end

  test "Change template saves the activity a template starts, shown on its page and the list",
       ctx do
    template = template_fixture(ctx.team, "Monday night training")
    path = ~p"/teams/#{ctx.team}/templates/#{template.id}/edit"
    {:ok, lv, _html} = live(ctx.conn, path)

    lv
    |> form("#template-form",
      template: %{start_time: "19:00", duration: "2.5h", place: "Hall", hours: "secondary"}
    )
    |> render_submit()

    assert_redirect(lv, ~p"/teams/#{ctx.team}/templates/#{template.id}")

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/templates/#{template.id}")
    assert has_element?(lv, "#template-details", "19:00")
    assert has_element?(lv, "#template-details", "2h 30m")
    assert has_element?(lv, "#template-details", "Hall")
    assert has_element?(lv, "#template-details", "Secondary")
    assert has_element?(lv, "#template-edit[href='#{path}']")

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/templates")
    assert has_element?(lv, "#template-#{template.id}", "19:00 · 2h 30m")
  end

  test "Change template reads the duration as it is typed, and refuses one it can't", ctx do
    template = template_fixture(ctx.team)

    {:ok, lv, _html} =
      live(ctx.conn, ~p"/teams/#{ctx.team}/templates/#{template.id}/edit")

    lv |> form("#template-form", template: %{duration: "90"}) |> render_change()
    assert has_element?(lv, "#template_duration-read", "Reads as 1h 30m.")

    html = lv |> form("#template-form", template: %{duration: "two"}) |> render_submit()
    assert html =~ "Enter the duration like 45m, 2h, or 2.5h."
    refute has_element?(lv, "#template_duration-read")
  end

  test "Change tags leaves out the hours tags", ctx do
    hours = tag_fixture(ctx.team, "Primary Hours")
    activity_fixture(ctx.team, %{tags: ["Primary Hours"]})
    template = template_fixture(ctx.team, "Boat training")
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/templates/#{template.id}/tags/edit")

    refute has_element?(lv, "#tag-add-#{hours.id}")
  end

  test "a template gets tags from the team's tags", ctx do
    water = tag_fixture(ctx.team, "Flat Water")
    tag_fixture(ctx.team, "Medical")
    activity_fixture(ctx.team, %{tags: ["Flat Water"]})
    template = template_fixture(ctx.team, "Boat training")
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/templates/#{template.id}/tags/edit")

    # With no search, only tags the team's activities used.
    assert has_element?(lv, "#tag-most-used")
    assert has_element?(lv, "#tag-add-#{water.id}")
    refute has_element?(lv, "#tag-search-results", "Medical")

    lv |> form("#tag-search-form", %{tag_q: "flat"}) |> render_change()
    refute has_element?(lv, "#tag-search-results", "Medical")
    lv |> element("#tag-add-#{water.id}") |> render_click()
    assert has_element?(lv, "#template-tags #tag-#{water.id}", "Flat Water")
    refute has_element?(lv, "#tag-add-#{water.id}")

    lv |> form("#template-form") |> render_submit()

    template = Template |> Repo.get!(template.id) |> Repo.preload(template_tags: :tag)
    assert Enum.map(template.template_tags, & &1.tag.title) == ["Flat Water"]
  end

  test "a template's tags join the activity's tags in D4H", ctx do
    activity = activity_fixture(ctx.team)
    water = tag_fixture(ctx.team, "Flat Water")
    hours = tag_fixture(ctx.team, "Primary Hours")
    template = template_fixture(ctx.team, "Boat training", [], [water, hours])
    path = "/exercises/#{activity.d4h_activity_id}"
    test_pid = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      case {conn.method, String.ends_with?(conn.request_path, path)} do
        {"GET", true} ->
          Req.Test.json(conn, %{
            "id" => activity.d4h_activity_id,
            "tags" => [%{"resourceType" => "Tag", "id" => hours.d4h_tag_id}]
          })

        {"GET", false} ->
          Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

        {"POST", _activity?} ->
          send(test_pid, {:d4h_write, conn.request_path, Jason.decode!(body)})
          Req.Test.json(conn, %{"id" => activity.d4h_activity_id})
      end
    end)

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{activity.id}/templates")
    lv |> element("#add-template-#{template.id}") |> render_click()

    # The activity has Primary Hours already.
    assert has_element?(lv, "#template-tags #tag-#{water.id}")
    refute has_element?(lv, "#template-tags #tag-#{hours.id}")
    assert has_element?(lv, "#template-send", "Add to activity")

    assert has_element?(
             lv,
             ~s|#template-cancel[href="#{~p"/teams/#{ctx.team}/activities/#{activity.id}"}"]|
           )

    lv |> form("#template-lines") |> render_submit()

    assert_received {:d4h_write, tags_path, %{"tagIds" => tag_ids}}
    assert String.ends_with?(tags_path, path <> "/tags")
    assert tag_ids == Enum.sort([hours.d4h_tag_id, water.d4h_tag_id])
    assert Repo.get!(Activity, activity.id).tags == ["Flat Water", "Primary Hours"]
    assert_redirect(lv, ~p"/teams/#{ctx.team}/activities/#{activity.id}")
  end

  test "a template's Tax credit hours tags an activity with no hours tag, and only one", ctx do
    secondary = tag_fixture(ctx.team, "Secondary Hours")
    primary = tag_fixture(ctx.team, "Primary Hours")
    untagged = activity_fixture(ctx.team, %{tags: []})
    tagged = activity_fixture(ctx.team)

    template =
      ctx.team
      |> template_fixture("Boat training")
      |> Ecto.Changeset.change(hours: "secondary")
      |> Repo.update!()

    other = template_fixture(ctx.team, "Truck check")

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{untagged.id}/templates")
    lv |> element("#add-template-#{template.id}") |> render_click()
    assert has_element?(lv, "#template-tags #tag-#{secondary.id}")

    # The first template picked sets the hours.
    lv |> element("#add-template-#{other.id}") |> render_click()
    refute has_element?(lv, "#template-tags #tag-#{primary.id}")

    # Hours someone chose stay.
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{tagged.id}/templates")
    lv |> element("#add-template-#{template.id}") |> render_click()
    refute has_element?(lv, "#template-tags #tag-#{secondary.id}")
  end

  test "Change template takes Enough at and Full at, checked as on the activity form (#447)",
       ctx do
    template = template_fixture(ctx.team, "Pancake breakfast")
    path = ~p"/teams/#{ctx.team}/templates/#{template.id}/edit"
    {:ok, lv, _html} = live(ctx.conn, path)

    html =
      lv |> form("#template-form", template: %{enough_at: "10", full_at: "8"}) |> render_submit()

    assert html =~ "Enter 10 or more, since Enough at is 10."

    lv |> form("#template-form", template: %{enough_at: "10", full_at: "14"}) |> render_submit()
    assert_redirect(lv, ~p"/teams/#{ctx.team}/templates/#{template.id}")

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/templates/#{template.id}")
    assert has_element?(lv, "#template-details", "Enough at")
    assert has_element?(lv, "#template-details", "14")
  end

  defp numbers_template(team, title, enough_at, full_at) do
    team
    |> template_fixture(title)
    |> Ecto.Changeset.change(enough_at: enough_at, full_at: full_at)
    |> Repo.update!()
  end

  defp coming_activity(team, attrs \\ %{}) do
    starts_at = DateTime.utc_now() |> DateTime.add(7, :day) |> DateTime.truncate(:second)

    # The refresh's changeset never takes the numbers, so the fixture can't either.
    team
    |> activity_fixture(%{started_at: starts_at, finished_at: DateTime.add(starts_at, 3, :hour)})
    |> Ecto.Changeset.change(attrs)
    |> Repo.update!()
  end

  test "a template sets Enough at and Full at on an open activity with neither, sending nothing (#447)",
       ctx do
    breakfast = numbers_template(ctx.team, "Pancake breakfast", 10, 14)
    other = numbers_template(ctx.team, "Barbecue", 3, nil)
    activity = coming_activity(ctx.team)
    test_pid = self()

    Req.Test.stub(App.Adapter.D4H, fn
      %{method: "GET"} = conn ->
        Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

      conn ->
        send(test_pid, {:d4h_write, conn.method, conn.request_path})
        Req.Test.json(conn, %{})
    end)

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{activity.id}/templates")
    lv |> element("#add-template-#{breakfast.id}") |> render_click()
    assert has_element?(lv, "#template-numbers-table #numbers", "10")
    assert has_element?(lv, "#template-numbers-table #numbers", "14")

    # The first template added wins, and Remove takes the pair.
    lv |> element("#add-template-#{other.id}") |> render_click()
    assert has_element?(lv, "#template-numbers-table #numbers", "14")
    lv |> element("#numbers-remove") |> render_click()
    refute has_element?(lv, "#template-numbers")
    lv |> element("#add-template-#{breakfast.id}") |> render_click()

    lv |> form("#template-lines") |> render_submit()

    refute_received {:d4h_write, _method, _path}
    flash = assert_redirect(lv, ~p"/teams/#{ctx.team}/activities/#{activity.id}")
    assert flash["info"] == "Enough at 10 and Full at 14 set."
    assert %{enough_at: 10, full_at: 14} = Repo.get!(Activity, activity.id)

    {:ok, history, _html} =
      live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{activity.id}/history")

    assert render(history) =~ "Enough at set to 10. Full at set to 14"
  end

  test "a template leaves the numbers of an activity with either, or one that started (#447)",
       ctx do
    breakfast = numbers_template(ctx.team, "Pancake breakfast", 10, 14)

    for {activity, why} <- [
          {coming_activity(ctx.team, %{full_at: 20}), "the activity has its own."},
          {activity_fixture(ctx.team), "the activity has started."}
        ] do
      {:ok, lv, _html} =
        live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{activity.id}/templates")

      lv |> element("#add-template-#{breakfast.id}") |> render_click()
      refute has_element?(lv, "#template-numbers")
      assert has_element?(lv, "#template-numbers-left-out", why)
    end
  end

  test "a template gets groups whose members it adds", ctx do
    managers = group_fixture(ctx.team, %{title: "Search Managers"})
    template = template_fixture(ctx.team, "Managers' training")
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/templates/#{template.id}/groups/edit")

    lv |> element("#group-add-#{managers.id}") |> render_click()
    assert has_element?(lv, "#template-groups #group-#{managers.id}", "Search Managers")
    refute has_element?(lv, "#group-add-#{managers.id}")

    lv |> form("#template-form") |> render_submit()

    template = Template |> Repo.get!(template.id) |> Repo.preload(template_groups: :group)

    assert Enum.map(template.template_groups, & &1.group.title) == ["Search Managers"]
  end

  test "a template's groups' members are added to the activity in D4H", ctx do
    starts = DateTime.utc_now() |> DateTime.add(3, :day) |> DateTime.truncate(:second)
    activity = activity_fixture(ctx.team, %{started_at: starts})
    managers = group_fixture(ctx.team, %{title: "Search Managers"})
    mike = member_fixture(ctx.team, %{name: "Mike"})
    signed_up = member_fixture(ctx.team, %{name: "Signed up"})
    retired = member_fixture(ctx.team, %{name: "Retired", d4h_status: "RETIRED"})
    for member <- [mike, signed_up, retired], do: group_member_fixture(managers, member)
    attendance_fixture(activity, signed_up, %{status: "requested"})
    template = template_fixture(ctx.team, "Managers' training", [], [], [managers])
    path = "/exercises/#{activity.d4h_activity_id}"
    test_pid = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      case {conn.method, String.ends_with?(conn.request_path, path)} do
        {"GET", true} ->
          Req.Test.json(conn, %{"id" => activity.d4h_activity_id, "published" => false})

        {"GET", false} ->
          Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

        {"POST", _activity?} ->
          json = Jason.decode!(body)
          send(test_pid, {:d4h_write, json})

          Req.Test.json(conn, %{
            "id" => System.unique_integer([:positive]),
            "activity" => %{"resourceType" => "Exercise", "id" => json["activityId"]},
            "member" => %{"id" => json["memberId"]},
            "status" => json["status"],
            "startsAt" => json["startsAt"],
            "endsAt" => json["endsAt"]
          })
      end
    end)

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{activity.id}/templates")
    lv |> element("#add-template-#{template.id}") |> render_click()
    assert has_element?(lv, "#template-groups #group-#{managers.id}", "Search Managers")
    assert has_element?(lv, "#template-send", "Add to activity")

    lv |> form("#template-lines") |> render_submit()

    # Only Mike: the signed-up member is on the activity, and the retired one isn't current.
    assert_received {:d4h_write, %{"memberId" => mike_id, "status" => "REQUESTED"}}
    assert mike_id == mike.d4h_member_id
    refute_received {:d4h_write, _json}

    assert %ChangeSet{source: :template} = Repo.get_by!(ChangeSet, activity_id: activity.id)
    flash = assert_redirect(lv, ~p"/teams/#{ctx.team}/activities/#{activity.id}")
    assert flash["info"] == "1 member added."

    # The copy has Mike at once, as No reply.
    assert Repo.get_by!(App.Model.Attendance, activity_id: activity.id, member_id: mike.id).status ==
             "requested"
  end

  defp cause_field(team) do
    custom_field_fixture(team, %{
      title: "Primary Cause",
      field_type: "single_choice",
      options: [
        %{"id" => 1, "label" => "Lost", "ordering" => 0, "archived" => false},
        %{"id" => 2, "label" => "Injured", "ordering" => 1, "archived" => false}
      ]
    })
  end

  defp incident_template(team, title, items, values) do
    template = template_fixture(team, title, items)
    changes = [activity_kind: "incident", custom_values: values]
    template |> Ecto.Changeset.change(changes) |> Repo.update!()
  end

  test "Change fields shows the kind's fields and saves the filled ones", ctx do
    cause = cause_field(ctx.team)
    custom_field_fixture(ctx.team, %{target: "event", title: "Event Leader"})
    template = incident_template(ctx.team, "Lost hiker", [], %{})
    path = ~p"/teams/#{ctx.team}/templates/#{template.id}/fields/edit"
    {:ok, lv, _html} = live(ctx.conn, path)

    assert has_element?(lv, "#custom-field-#{cause.d4h_custom_field_id}")
    refute has_element?(lv, "#template-fields", "Event Leader")

    lv
    |> form("#template-form", fields: %{"#{cause.d4h_custom_field_id}" => "1"})
    |> render_submit()

    template = Repo.get!(Template, template.id)
    assert template.custom_values == %{"#{cause.d4h_custom_field_id}" => [1]}

    {:ok, _lv, html} = live(ctx.conn, ~p"/teams/#{ctx.team}/templates")
    assert html =~ "Incident"
  end

  test "a template for any kind has no fields, and a new kind drops the old values", ctx do
    cause = cause_field(ctx.team)
    template = template_fixture(ctx.team, "Truck 1")
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/templates/#{template.id}")
    refute has_element?(lv, "#template-edit-fields")
    assert has_element?(lv, "#template-no-fields", "one kind of activity")

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/templates/#{template.id}/fields/edit")
    assert has_element?(lv, "#template-no-fields", "for any kind")
    refute has_element?(lv, "#template-save")

    values = %{"#{cause.d4h_custom_field_id}" => [1]}
    template = incident_template(ctx.team, "Lost hiker", [], values)
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/templates/#{template.id}/edit")
    assert has_element?(lv, "#template-form", "A new kind drops the 1 field value.")

    lv |> form("#template-form", template: %{activity_kind: "exercise"}) |> render_submit()
    assert Repo.get!(Template, template.id).custom_values == %{}
  end

  test "a template's hours tag is its Tax credit hours, and its groups a table", ctx do
    hours = tag_fixture(ctx.team, "Primary Hours")
    water = tag_fixture(ctx.team, "Flat Water")
    boat = group_fixture(ctx.team, %{title: "Boat crew"})
    group_member_fixture(boat, member_fixture(ctx.team, %{name: "Sam Rivera"}))
    group_member_fixture(boat, member_fixture(ctx.team, %{name: "Ty Wong"}))
    template = template_fixture(ctx.team, "Boat training", [], [water, hours], [boat])
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/templates/#{template.id}")

    assert has_element?(lv, "#template-groups-table #group-#{boat.id}", "Boat crew")
    assert has_element?(lv, "#group-#{boat.id}-members", "2")
    assert has_element?(lv, "#template-details", "Primary")
    assert has_element?(lv, "#template-tags", "Flat Water")
    refute has_element?(lv, "#template-tags", "Primary Hours")
    assert has_element?(lv, "#template-actions #template-edit-tags", "Change tags")
  end

  test "a template's page shows what it adds, and deletes it from its Actions", ctx do
    cause = cause_field(ctx.team)
    values = %{"#{cause.d4h_custom_field_id}" => [2]}
    template = incident_template(ctx.team, "Lost hiker", [{ctx.radio, 90}], values)
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/templates/#{template.id}")

    assert has_element?(lv, "#template-details", "Incident")
    assert has_element?(lv, "#template-items-table", "Radio 7")
    assert has_element?(lv, "#template-items-table", "1h 30m")
    assert has_element?(lv, "#template-fields-#{cause.d4h_custom_field_id}", "Injured")

    assert has_element?(
             lv,
             ~s|#template-edit[href="#{~p"/teams/#{ctx.team}/templates/#{template.id}/edit"}"]|
           )

    assert has_element?(lv, "#template-items #template-edit-items", "Change items")
    assert has_element?(lv, "#template-groups #template-edit-groups", "Add groups")
    assert has_element?(lv, "#template-edit-fields", "Change fields")

    assert has_element?(lv, "#template-actions #template-actions-items", "Change items")
    assert has_element?(lv, "#template-actions #template-actions-groups", "Add groups")
    assert has_element?(lv, "#template-actions #template-actions-fields", "Change fields")

    assert has_element?(
             lv,
             "#template-actions #template-delete[data-confirm-button='Delete template']"
           )

    refute has_element?(lv, "#template-actions #template-edit-items")

    {:ok, _lv, html} =
      lv
      |> element("#template-delete")
      |> render_click()
      |> follow_redirect(ctx.conn, ~p"/teams/#{ctx.team}/templates")

    assert html =~ "Deleted the Lost hiker template."
    refute Repo.get(Template, template.id)
  end

  test "Change template has no Delete, and Cancel goes back to the template", ctx do
    template = template_fixture(ctx.team, "Truck 1")
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/templates/#{template.id}/edit")

    assert has_element?(lv, "h1", "Change Truck 1")
    refute has_element?(lv, "#template-delete")

    assert has_element?(
             lv,
             ~s|#template-cancel[href="#{~p"/teams/#{ctx.team}/templates/#{template.id}"}"]|
           )
  end

  test "a template fills in the incident's empty fields in D4H", ctx do
    cause = cause_field(ctx.team)
    agency = custom_field_fixture(ctx.team, %{title: "Requesting Agency"})
    cause_id = "#{cause.d4h_custom_field_id}"
    agency_id = "#{agency.d4h_custom_field_id}"

    activity =
      activity_fixture(ctx.team, %{
        activity_kind: "incident",
        custom_values: %{agency_id => "Surrey RCMP"}
      })

    template =
      incident_template(ctx.team, "Lost hiker", [], %{cause_id => [1], agency_id => "RCMP"})

    test_pid = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      case conn.method do
        "GET" ->
          Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

        method ->
          send(test_pid, {:d4h_write, method, conn.request_path, Jason.decode!(body)})

          Req.Test.json(
            conn,
            App.RecordsStub.activity_json(activity.d4h_activity_id, %{
              "resourceType" => "Incident"
            })
          )
      end
    end)

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{activity.id}/templates")
    assert has_element?(lv, "#template-#{template.id}", "Incident: 0 items, 2 fields")
    lv |> element("#add-template-#{template.id}") |> render_click()

    # The agency is filled in already, so only the cause goes.
    assert has_element?(lv, "#template-fields #field-#{cause_id}", "Lost")
    refute has_element?(lv, "#template-fields #field-#{agency_id}")

    lv |> form("#template-lines") |> render_submit()

    assert_received {:d4h_write, "PATCH", path, body}
    assert String.ends_with?(path, "/incidents/#{activity.d4h_activity_id}")

    assert body == %{
             "customFieldValues" => [%{"id" => cause.d4h_custom_field_id, "value" => [1]}]
           }

    refute_received {:d4h_write, _method, _path, _body}

    flash = assert_redirect(lv, ~p"/teams/#{ctx.team}/activities/#{activity.id}")
    assert flash["info"] == "1 field filled in."

    assert Repo.get!(Activity, activity.id).custom_values == %{
             cause_id => [1],
             agency_id => "Surrey RCMP"
           }
  end

  test "when the tags fail after the fields went, the page leaves and says the fields went",
       ctx do
    cause = cause_field(ctx.team)
    water = tag_fixture(ctx.team, "Flat Water")
    activity = activity_fixture(ctx.team, %{activity_kind: "incident"})
    values = %{"#{cause.d4h_custom_field_id}" => [1]}

    template =
      ctx.team
      |> template_fixture("Lost hiker", [], [water])
      |> Ecto.Changeset.change(activity_kind: "incident", custom_values: values)
      |> Repo.update!()

    patched = :atomics.new(1, [])

    # D4H takes the fields, then refuses the read before the tags.
    Req.Test.stub(App.Adapter.D4H, fn conn ->
      case {conn.method, :atomics.get(patched, 1)} do
        {"GET", 0} ->
          Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

        {"GET", _patched} ->
          conn |> Plug.Conn.put_status(400) |> Req.Test.json(%{"message" => "Refused"})

        {"PATCH", _patched} ->
          :atomics.put(patched, 1, 1)

          Req.Test.json(
            conn,
            App.RecordsStub.activity_json(activity.d4h_activity_id, %{
              "resourceType" => "Incident"
            })
          )
      end
    end)

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{activity.id}/templates")
    lv |> element("#add-template-#{template.id}") |> render_click()
    lv |> form("#template-lines") |> render_submit()

    flash = assert_redirect(lv, ~p"/teams/#{ctx.team}/activities/#{activity.id}")
    assert flash["error"] =~ ~r/^1 field filled in\. The change was not sent\./
  end

  test "a published activity's fields are left out", ctx do
    cause = cause_field(ctx.team)
    activity = activity_fixture(ctx.team, %{activity_kind: "incident", is_published: true})

    values = %{"#{cause.d4h_custom_field_id}" => [1]}
    template = incident_template(ctx.team, "Lost hiker", [{ctx.radio, 60}], values)

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{activity.id}/templates")
    lv |> element("#add-template-#{template.id}") |> render_click()

    refute has_element?(lv, "#template-fields")
    assert has_element?(lv, "#template-fields-locked", "the activity is published")
    assert has_element?(lv, "#template-lines-table")
  end

  # A template still logs a truck's hours after an activity, but adds nobody.
  test "after the start, a template's items go and its groups are left out", ctx do
    activity = activity_fixture(ctx.team)
    managers = group_fixture(ctx.team, %{title: "Search Managers"})
    group_member_fixture(managers, member_fixture(ctx.team))
    template = template_fixture(ctx.team, "Command response", [{ctx.radio, 90}], [], [managers])
    test_pid = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      case conn.method do
        "GET" ->
          Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

        "POST" ->
          json = Jason.decode!(body)
          send(test_pid, {:d4h_write, json})
          Req.Test.json(conn, %{"id" => System.unique_integer([:positive])})
      end
    end)

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{activity.id}/templates")
    lv |> element("#add-template-#{template.id}") |> render_click()
    lv |> form("#template-lines") |> render_submit()

    assert_received {:d4h_write, %{"equipmentId" => _}}
    refute_received {:d4h_write, %{"status" => "REQUESTED"}}
    flash = assert_redirect(lv, ~p"/teams/#{ctx.team}/activities/#{activity.id}")
    assert flash["info"] == "1 item added. Its groups were left out: the activity has started."
  end

  test "a template's items go to D4H as usages on the activity", ctx do
    activity = activity_fixture(ctx.team)
    template = template_fixture(ctx.team, "Truck 2", [{ctx.truck, 0}, {ctx.radio, 90}])
    test_pid = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      case conn.method do
        "GET" ->
          Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

        "POST" ->
          json = Jason.decode!(body)
          send(test_pid, {:d4h_write, json})

          Req.Test.json(conn, %{
            "id" => System.unique_integer([:positive]),
            "activity" => %{"resourceType" => "Exercise", "id" => json["activityId"]},
            "equipment" => %{"id" => json["equipmentId"]}
          })
      end
    end)

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{activity.id}/templates")
    lv |> element("#add-template-#{template.id}") |> render_click()
    assert has_element?(lv, "#line-#{ctx.radio.id}")

    assert has_element?(lv, "#km-#{ctx.truck.id}")
    refute has_element?(lv, "#km-#{ctx.radio.id}")

    lv
    |> form("#template-lines",
      hours: %{"#{ctx.radio.id}" => "1"},
      km: %{"#{ctx.truck.id}" => "35"}
    )
    |> render_submit()

    truck_id = ctx.truck.d4h_equipment_id
    assert_received {:d4h_write, %{"equipmentId" => ^truck_id} = truck_json}
    refute Map.has_key?(truck_json, "duration")
    assert truck_json["distance"] == 35_000
    assert_received {:d4h_write, %{"equipmentId" => radio_id, "duration" => 60}}
    assert radio_id == ctx.radio.d4h_equipment_id

    assert %ChangeSet{source: :equipment} = Repo.get_by!(ChangeSet, activity_id: activity.id)
    assert_redirect(lv, ~p"/teams/#{ctx.team}/activities/#{activity.id}")
  end

  test "the activity page shows its equipment", ctx do
    activity = activity_fixture(ctx.team)
    equipment_usage_fixture(activity, ctx.radio)

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{activity.id}/equipment")
    assert has_element?(lv, "#activity-equipment-table", "Radio 7")
    assert has_element?(lv, "#activity-equipment .page-actions #activity-equipment-add")

    assert has_element?(
             lv,
             ~s{#activity-actions #activity-actions-add-equipment[href="/teams/#{ctx.team.subdomain}/activities/#{activity.id}/equipment/add"]},
             "Add equipment"
           )
  end

  test "same as last copies the previous activity's items", ctx do
    earlier =
      activity_fixture(ctx.team, %{
        started_at: ~U[2026-09-01 10:00:00Z],
        finished_at: ~U[2026-09-01 12:00:00Z]
      })

    equipment_usage_fixture(earlier, ctx.phone, %{minutes: 60})
    activity = activity_fixture(ctx.team)

    {:ok, lv, _html} =
      live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{activity.id}/equipment/add")

    lv |> element("#equipment-add-last") |> render_click()

    assert lv |> element("#hours-#{ctx.phone.id}") |> render() =~ ~s(value="1")
    assert length(Repo.all(EquipmentUsage)) == 1
  end

  test "same as last counts what it adds, and says why the rest stay out", ctx do
    earlier =
      activity_fixture(ctx.team, %{
        started_at: ~U[2026-09-01 10:00:00Z],
        finished_at: ~U[2026-09-01 12:00:00Z]
      })

    for item <- [ctx.phone, ctx.radio, ctx.truck], do: equipment_usage_fixture(earlier, item)
    ctx.radio |> Ecto.Changeset.change(status: "lost") |> Repo.update!()
    activity = activity_fixture(ctx.team)
    equipment_usage_fixture(activity, ctx.truck)

    {:ok, lv, _html} =
      live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{activity.id}/equipment/add")

    assert has_element?(lv, "#equipment-add-last", "Add 1 item")
    assert has_element?(lv, "#last-#{ctx.radio.id} .badge", "Lost")
    assert has_element?(lv, "#last-#{ctx.truck.id}", "On the activity already")

    lv |> element("#equipment-add-last") |> render_click()

    assert has_element?(lv, "#hours-#{ctx.phone.id}")
    refute has_element?(lv, "#hours-#{ctx.radio.id}")
    assert has_element?(lv, "#last-#{ctx.phone.id}", "In the list to add")
    assert has_element?(lv, "#equipment-add-last[disabled]", "Add 0 items")
  end

  test "a D4H team adds, retires, and deletes items here, and opens them in D4H (#1149)", ctx do
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment")
    assert has_element?(lv, "#equipment-add", "Add item")

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment/#{ctx.truck.id}")

    actions =
      lv
      |> render()
      |> Floki.parse_document!()
      |> Floki.find("#item-actions li")
      |> Enum.map(&(&1 |> Floki.text() |> String.trim()))

    assert actions == ["Change item", "Retire item", "Open in D4H", "Delete item"]

    assert has_element?(
             lv,
             ~s(#item-actions a[href$="/team/equipment/view/#{ctx.truck.d4h_equipment_id}"]),
             "Open in D4H"
           )
  end

  describe "a member (#1250)" do
    setup ctx do
      team = ctx.team |> Ecto.Changeset.change(member_logins: true) |> Repo.update!()
      cam = member_fixture(team, %{name: "Cameron Ruiz", d4h_permission: 2})
      user = App.AccountsFixtures.user_fixture(%{email: cam.email})
      %{team: team, as_cam: log_in_user(build_conn(), user)}
    end

    test "browses Equipment from the side navigation, with no Add item or Equipment settings (DW1)",
         ctx do
      {:ok, lv, html} = live(ctx.as_cam, ~p"/teams/#{ctx.team}/equipment")
      assert has_element?(lv, "#side-nav-equipment[aria-current=page]")
      assert has_element?(lv, "#equipment-items-place-yard #item-#{ctx.radio.id}", "Radio 7")
      assert has_element?(lv, "#equipment-items-place-costing #item-#{ctx.phone.id}")
      assert has_element?(lv, "#equipment-view-in-service")
      assert has_element?(lv, "#equipment-scanner [data-scan-start]")
      refute has_element?(lv, "#equipment-actions")
      refute has_element?(lv, "#equipment-add")
      refute has_element?(lv, "#equipment-settings")
      assert Web.MainButtons.problems(html) == []

      lv |> form("#equipment-filter", form: %{q: "radio 7"}) |> render_change()
      assert has_element?(lv, "#item-#{ctx.radio.id}")
      refute has_element?(lv, "#item-#{ctx.phone.id}")

      lv |> form("#equipment-filter", form: %{q: "", place: "Costing"}) |> render_change()
      assert has_element?(lv, "#item-#{ctx.phone.id}")
      refute has_element?(lv, "#item-#{ctx.radio.id}")
    end

    test "an empty page on a Records team tells a member a team admin adds items" do
      %{user: admin, team: team} = records_team_with_user_fixture()
      team = team |> Ecto.Changeset.change(member_logins: true) |> Repo.update!()
      cam = member_fixture(team, %{d4h_permission: 2})
      user = App.AccountsFixtures.user_fixture(%{email: cam.email})

      {:ok, lv, _html} = live(log_in_user(build_conn(), user), ~p"/teams/#{team}/equipment")
      assert has_element?(lv, "#no-equipment", "Items show here once a team admin adds them.")
      refute has_element?(lv, "#no-equipment", "Add the team's first item.")

      {:ok, lv, _html} = live(log_in_user(build_conn(), admin), ~p"/teams/#{team}/equipment")
      assert has_element?(lv, "#no-equipment", "Add the team's first item.")
    end

    test "Scan a barcode opens its item (DW1)", ctx do
      item = equipment_item_fixture(ctx.team, %{title: "Thermal camera 2", barcode: "SF0119"})
      {:ok, lv, _html} = live(ctx.as_cam, ~p"/teams/#{ctx.team}/equipment")

      lv |> element("#equipment-scanner") |> render_hook("scanned", %{"code" => "SF9999"})
      assert has_element?(lv, "#scan-message", "No item has the barcode SF9999.")

      lv |> element("#equipment-scanner") |> render_hook("scanned", %{"code" => "SF0119"})
      assert_redirect(lv, ~p"/teams/#{ctx.team}/equipment/#{item.id}")
    end
  end

  # #1224. A draft opens where the person last worked; the rest open their results.
  describe "batches" do
    setup do
      context = App.EquipmentBatchFixtures.batch_team_fixture()
      Map.put(context, :conn, log_in_user(build_conn(), context.user))
    end

    test "lists each with its status, linked to where it stands (DW1)", context do
      %{conn: conn, team: team} = context
      base = "/teams/#{team.subdomain}/equipment/batches"

      batches =
        for status <- [:draft, :sending, :needs_attention, :sent], into: %{} do
          batch = App.EquipmentBatchFixtures.batch_fixture(context, %{"name" => "#{status}"})
          {status, batch |> Ecto.Changeset.change(status: status) |> Repo.update!()}
        end

      # One said to be sending with nothing running is settled before it shows.
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment")
      refute has_element?(lv, "#equipment-batches", "Sending")
      assert has_element?(lv, ~s(#equipment-add-batch[href="#{base}/new"]), "Add batch")

      for {status, label, rest} <- [
            {:draft, "Draft", "?resume=true"},
            {:needs_attention, "Needs attention", "/results"},
            {:sent, "Sent", "/results"}
          ] do
        row = "#batch-#{batches[status].id}"
        assert has_element?(lv, row, label)
        assert has_element?(lv, ~s(#{row} a[href="#{base}/#{batches[status].id}#{rest}"]))
      end
    end

    test "aren't there with the switch off, or before the first one", context do
      %{conn: conn, team: team} = context
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment")
      assert has_element?(lv, "#equipment-add-batch")
      refute has_element?(lv, "#equipment-batches")

      App.EquipmentBatchFixtures.batch_fixture(context)
      team |> Ecto.Changeset.change(equipment_batches_enabled: false) |> Repo.update!()
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment")
      refute has_element?(lv, "#equipment-add-batch")
      refute has_element?(lv, "#equipment-batches")
    end
  end
end
