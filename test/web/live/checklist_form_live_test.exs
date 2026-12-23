defmodule Web.ChecklistFormLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.Check
  alias App.Model.Checklist
  alias App.Model.EquipmentKind
  alias App.Repo

  setup %{conn: conn} do
    %{team: team, user: user} = user_with_team_fixture()
    team = team |> Ecto.Changeset.change(checklists_enabled: true) |> Repo.update!()
    %{conn: log_in_user(conn, user), team: team}
  end

  test "a contents checklist needs no typed lines, and its page says what it lists", ctx do
    %{conn: conn, team: team} = ctx
    kind = Repo.insert!(%EquipmentKind{team_id: team.id, d4h_kind_id: 88, title: "Compartments"})
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/checks/new")

    lv |> form("#checklist-form", checklist: %{contents: "true"}) |> render_change()
    assert has_element?(lv, "label", "Lines (optional)")

    {:ok, lv, _html} =
      lv
      |> form("#checklist-form",
        checklist: %{
          name: "Weekly compartment check",
          lines: "",
          contents: "true",
          covers: "kind",
          kind_id: kind.id,
          how_often: "every_week",
          who: "everyone"
        }
      )
      |> render_submit()
      |> follow_redirect(conn)

    assert [%Checklist{contents: true, lines: []}] = Checklist.get_all(team)
    assert has_element?(lv, "#checklist-contents", "what D4H says is directly inside each item")
  end

  test "a failed save shows the error summary, and typing takes it away", ctx do
    %{conn: conn, team: team} = ctx
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/checks/new")

    lv |> form("#checklist-form", checklist: %{lines: "Tires"}) |> render_submit()

    assert has_element?(
             lv,
             ~s{#checklist-form .error-summary[phx-hook="ErrorSummary"][tabindex="-1"] a[href="#checklist_name"]},
             "Enter a name."
           )

    lv |> form("#checklist-form", checklist: %{covers: "items"}) |> render_change()
    lv |> form("#checklist-form", checklist: %{covers: "items"}) |> render_submit()
    assert has_element?(lv, ~s{.error-summary a[href="#checklist_item_pick"]}, "Add an item.")

    lv |> form("#checklist-form", checklist: %{name: "Truck check"}) |> render_change()
    refute has_element?(lv, "#checklist-form .error-summary")
  end

  test "a team admin adds a checklist for a category, then changes and deletes it", ctx do
    %{conn: conn, team: team} = ctx
    truck = Repo.insert!(%EquipmentKind{team_id: team.id, d4h_kind_id: 77, title: "Truck"})
    item = equipment_item_fixture(team, %{title: "Truck 1", d4h_kind_id: 77})

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/checks/new")

    lv
    |> form("#checklist-form", checklist: %{covers: "kind", kind_id: truck.id})
    |> render_change()

    assert render(lv) =~ "Truck 1 now, and any Truck added later."

    {:ok, lv, _html} =
      lv
      |> form("#checklist-form",
        checklist: %{
          name: "Weekly truck check",
          lines: "# Outside\nTires: pressure and tread",
          readings: "Odometer (km)",
          covers: "kind",
          kind_id: truck.id,
          how_often: "every_week",
          who: "everyone"
        }
      )
      |> render_submit()
      |> follow_redirect(conn)

    [checklist] = Checklist.get_all(team)
    assert has_element?(lv, "#flash-info", "Checklist added.")
    assert has_element?(lv, "#checklist-heading-0", "Outside")
    assert has_element?(lv, "#checklist-item-#{item.id}", "Truck 1")
    assert has_element?(lv, "#checklist-covers", "Every Truck")

    member = member_fixture(team)
    check_fixture(item, checklist, member)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/checks/#{checklist.id}/edit")

    for {label, value} <- [
          {"Every 2 months", "every_2_months"},
          {"Every 3 months", "every_3_months"},
          {"Every 6 months", "every_6_months"},
          {"Every year", "every_year"}
        ] do
      assert has_element?(lv, ~s(#checklist_how_often option[value="#{value}"]), label)
    end

    {:ok, lv, _html} =
      lv
      |> form("#checklist-form", checklist: %{name: "Truck weekly", how_often: "every_3_months"})
      |> render_submit()
      |> follow_redirect(conn)

    assert [%{name: "Truck weekly", how_often: :every_3_months}] = Checklist.get_all(team)
    assert has_element?(lv, "#checklist-how-often", "Every 3 months")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/checks/#{checklist.id}")

    {:ok, _lv, _html} =
      lv |> element("#checklist-delete") |> render_click() |> follow_redirect(conn)

    assert Checklist.get_all(team) == []
    assert [%{checklist_id: nil, checklist_name: name}] = Check.for_item(item)
    assert name == checklist.name
  end

  test "items picked by name", ctx do
    %{conn: conn, team: team} = ctx
    rope_a = equipment_item_fixture(team, %{title: "Rope kit A"})
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/checks/new")
    lv |> form("#checklist-form", checklist: %{covers: "items"}) |> render_change()

    lv
    |> form("#checklist-form")
    |> render_change(%{"_target" => ["item-id"], "item-id" => "#{rope_a.id}"})

    assert has_element?(lv, "#picked-#{rope_a.id}", "Rope kit A")

    lv
    |> form("#checklist-form",
      checklist: %{name: "Rope kit after use", lines: "Rope dry", covers: "items"}
    )
    |> render_submit()

    [checklist] = Checklist.get_all(team)
    assert checklist |> Checklist.covered_items() |> Enum.map(& &1.id) == [rope_a.id]
  end
end
