defmodule Web.CheckProblemsLiveTest do
  # What a contents check found besides Missing (#1224), on Problems and an item's Checks
  # tab, and Add item from a Not in D4H problem.
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.EquipmentKind
  alias App.Model.EquipmentProblem
  alias App.RecordsStub
  alias App.Repo

  setup %{conn: conn} do
    %{team: team, user: user} = user_with_team_fixture()

    team =
      team
      |> Ecto.Changeset.change(checklists_enabled: true, d4h_access_key: "key")
      |> Repo.update!()

    drawer = equipment_item_fixture(team, %{title: "Rescue 1 · Drawer 3", d4h_equipment_id: 300})
    equipment_item_fixture(team, %{title: "Rescue 2 · Drawer 1", d4h_equipment_id: 400})
    in_drawer = %{d4h_container_id: 300, location_title: nil}
    headlamp = equipment_item_fixture(team, Map.put(in_drawer, :title, "Headlamp 7"))

    found =
      equipment_item_fixture(team, %{
        title: "Headlamp 9",
        barcode: "CR0500",
        d4h_container_id: 400,
        location_title: nil
      })

    checklist =
      checklist_fixture(team, %{
        name: "Weekly compartment check",
        items: [drawer],
        contents: true,
        lines: ""
      })

    cameron = member_fixture(team, %{name: "Cameron Ruiz"})
    check = check_fixture(drawer, checklist, cameron)

    problem = fn attrs ->
      text = attrs.line_text

      %{
        team_id: team.id,
        equipment_item_id: drawer.id,
        check_id: check.id,
        note: "",
        line_key: String.downcase(text),
        inserted_at: check.inserted_at,
        updated_at: check.inserted_at
      }
      |> Map.merge(attrs)
      |> then(&struct!(EquipmentProblem, &1))
      |> Repo.insert!()
    end

    missing =
      problem.(%{
        missing_item_id: headlamp.id,
        line_text: "Missing: Headlamp 7",
        note: "Used on the Oct 30 search"
      })

    also = problem.(%{found_item_id: found.id, line_text: "Also here: Headlamp 9"})

    bag =
      problem.(%{
        found_title: "Pump bag",
        found_barcode: "CR0612",
        note: "Red bag, under the splints",
        line_text: "Not in D4H: Pump bag"
      })

    %{
      conn: log_in_user(conn, user),
      team: team,
      drawer: drawer,
      missing: missing,
      also: also,
      bag: bag
    }
  end

  test "Problems shows Also here and Not in D4H; Not in D4H has Add item, not Mark fixed (DW3)",
       ctx do
    %{conn: conn, team: team, missing: missing, also: also, bag: bag} = ctx
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/checks?view=problems")

    assert has_element?(lv, "#problem-#{missing.id}", "Missing: Headlamp 7")
    assert has_element?(lv, "#problem-#{missing.id}", "Used on the Oct 30 search")

    assert has_element?(
             lv,
             "#problem-#{missing.id}",
             "Closes by itself if a sync puts it somewhere else."
           )

    assert has_element?(lv, "#problem-#{also.id}", "Also here: Headlamp 9")

    assert has_element?(
             lv,
             "#problem-#{also.id}",
             "D4H has it in Rescue 2 · Drawer 1. Move it in D4H, and the next sync closes this."
           )

    assert has_element?(lv, "#problem-#{also.id}-fix", "Mark fixed")
    assert has_element?(lv, "#problem-#{bag.id}", "Not in D4H: Pump bag")
    assert has_element?(lv, "#problem-#{bag.id}", "CR0612 · Red bag, under the splints")
    refute has_element?(lv, "#problem-#{bag.id}-fix")

    assert has_element?(
             lv,
             ~s(#problem-#{bag.id}-add[href="#{~p"/teams/#{team}/equipment/new?#{[problem: bag.id]}"}"]),
             "Add item"
           )

    {:ok, tab, _html} = live(conn, ~p"/teams/#{team}/equipment/#{ctx.drawer.id}/checks")
    assert has_element?(tab, "#problem-#{bag.id}-add", "Add item")
    assert has_element?(tab, "#problem-#{also.id}-fix", "Mark fixed")
  end

  test "Add item from Not in D4H opens filled in, and adding the item closes it (DW3)", ctx do
    %{conn: conn, team: team, bag: bag} = ctx

    Repo.insert!(%EquipmentKind{
      team_id: team.id,
      d4h_kind_id: 7,
      d4h_category_id: 70,
      title: "Water Rescue Bags",
      item_type: "equipment"
    })

    RecordsStub.stub(fn _method, _path, body -> {200, Map.put(body, "id", 999)} end)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new?#{[problem: bag.id]}")

    assert has_element?(lv, "#equipment-item-from-problem", "From Cameron Ruiz’s check on")

    assert has_element?(
             lv,
             "#equipment-item-from-problem",
             "Found in Rescue 1 · Drawer 3. Adding it closes the problem."
           )

    assert has_element?(lv, ~s(#form_title[value="Pump bag"]))
    assert has_element?(lv, ~s(#form_barcode[value="CR0612"]))
    assert has_element?(lv, "#form_notes", "Red bag, under the splints")
    assert has_element?(lv, ~s(#form_place option[selected][value="Equipment:300"]))
    refute has_element?(lv, "#form_d4h_kind_id option[selected]")

    lv
    |> form("#equipment-item-form", form: %{d4h_kind_id: "7"})
    |> render_submit()

    assert_received {:records, "POST", "/equipment", body}
    assert %{"ref" => "Pump bag", "barcode" => "CR0612", "kindId" => 7} = body
    assert %{closed_as: :added, closed_at: %DateTime{}} = Repo.reload!(bag)
  end

  test "Add item from any other problem, or a closed one, is the plain form", ctx do
    %{conn: conn, team: team, also: also, bag: bag} = ctx
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new?#{[problem: also.id]}")
    refute has_element?(lv, "#equipment-item-from-problem")

    bag
    |> Ecto.Changeset.change(closed_at: DateTime.utc_now(), closed_as: :fixed)
    |> Repo.update!()

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new?#{[problem: bag.id]}")
    refute has_element?(lv, "#equipment-item-from-problem")
    refute has_element?(lv, ~s(#form_title[value="Pump bag"]))
  end
end
