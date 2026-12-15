defmodule Web.CheckRunContentsLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.Check
  alias App.Model.EquipmentProblem
  alias App.RecordsStub
  alias App.Repo

  # Contents checks (#407): a checklist that lists what the copy says is directly inside.
  setup %{conn: conn} do
    %{team: team, user: user} = member_with_login_fixture(%{name: "Cameron Ruiz"})

    team =
      team
      |> Ecto.Changeset.change(checklists_enabled: true, d4h_access_key: "key")
      |> Repo.update!()

    drawer =
      equipment_item_fixture(team, %{
        title: "Rescue 1 · Drawer 3",
        d4h_equipment_id: 300,
        d4h_kind_id: 88,
        kind: "Rescue Truck Compartments"
      })

    inside = &equipment_item_fixture(team, Map.put(&1, :d4h_container_id, 300))
    splint = inside.(%{title: "SAM splint 1", barcode: "SF0412", d4h_equipment_id: 301})
    headlamp = inside.(%{title: "Headlamp 7", d4h_equipment_id: 302})
    kit = inside.(%{title: "Trauma kit 4", d4h_equipment_id: 303, d4h_kind_id: 89})
    inside.(%{title: "Old radio", d4h_equipment_id: 304, status: "lost", barcode: "LOST1"})

    for n <- 1..12,
        do: equipment_item_fixture(team, %{title: "Gauze #{n}", d4h_container_id: 303})

    elsewhere =
      equipment_item_fixture(team, %{
        title: "Headlamp 9",
        barcode: "SF0500",
        d4h_equipment_id: 400,
        location_title: "Hall"
      })

    checklist =
      checklist_fixture(team, %{
        name: "Weekly compartment check",
        covers: :kind,
        d4h_kind_id: 88,
        contents: true,
        lines: "Drawer latches and slides"
      })

    checklist_fixture(team, %{
      name: "Kit check",
      covers: :kind,
      d4h_kind_id: 89,
      contents: true,
      lines: ""
    })

    %{
      conn: log_in_user(conn, user),
      team: team,
      drawer: drawer,
      splint: splint,
      headlamp: headlamp,
      kit: kit,
      elsewhere: elsewhere,
      checklist: checklist
    }
  end

  defp run_path(team, item), do: ~p"/teams/#{team}/equipment/#{item.id}/checks/new"

  defp tap(lv, item, value),
    do: lv |> element("#check-inside-#{item.id}-#{value}") |> render_click()

  test "lists each item directly inside, A to Z, with All here, then the typed lines (DW1)",
       ctx do
    %{conn: conn, team: team, drawer: drawer, splint: splint, headlamp: headlamp, kit: kit} = ctx
    {:ok, lv, html} = live(conn, run_path(team, drawer))

    assert has_element?(lv, "#check-contents", "What D4H says is inside")
    assert has_element?(lv, "#check-contents", "3 items. Scan a barcode or tap Here.")
    assert has_element?(lv, "#check-inside-#{splint.id}-about", "SF0412")
    assert has_element?(lv, "#check-inside-#{headlamp.id}-about", "No barcode")

    assert has_element?(
             lv,
             "#check-inside-#{kit.id}-about",
             "12 items inside, on its own check"
           )

    refute html =~ "Gauze"
    refute html =~ "Old radio"
    assert has_element?(lv, "#check-all-ok", "All here")
    assert has_element?(lv, "#check-barcodes", "Scan barcodes")
    refute has_element?(lv, "#check-several")

    [headlamp_at, splint_at, kit_at, line_at] =
      Enum.map(
        [
          "check-inside-#{headlamp.id}",
          "check-inside-#{splint.id}",
          "check-inside-#{kit.id}",
          "check-line-0"
        ],
        &elem(:binary.match(html, ~s(id="#{&1}")), 0)
      )

    assert headlamp_at < splint_at and splint_at < kit_at and kit_at < line_at

    tap(lv, headlamp, "missing")
    lv |> element("#check-all-ok") |> render_click()

    assert has_element?(lv, ~s(#check-inside-#{headlamp.id}-missing[aria-pressed="true"]))
    assert has_element?(lv, ~s(#check-inside-#{splint.id}-here[aria-pressed="true"]))
    assert has_element?(lv, ~s(#check-inside-#{kit.id}-here[aria-pressed="true"]))
    assert has_element?(lv, ~s(#check-line-0-ok[aria-pressed="true"]))
  end

  test "Missing opens one problem on the container keyed by the item, sending nothing (DW2)",
       ctx do
    %{conn: conn, team: team, drawer: drawer, headlamp: headlamp} = ctx
    RecordsStub.stub(fn _method, _path, _body -> {500, %{}} end)
    {:ok, lv, _html} = live(conn, run_path(team, drawer))

    tap(lv, headlamp, "missing")
    lv |> element("#check-all-ok") |> render_click()

    {:ok, _tab, _html} =
      lv
      |> form("#check-form", %{contents_notes: %{"#{headlamp.id}" => "Used on the Oct 30 search"}})
      |> render_submit()
      |> follow_redirect(conn)

    refute_received {:records, _method, _path, _body}

    assert [problem] = EquipmentProblem.open_for_item(drawer)
    assert problem.line_text == "Missing: Headlamp 7"
    assert problem.missing_item_id == headlamp.id
    assert problem.note == "Used on the Oct 30 search"
    assert Repo.reload!(drawer).status == "operational"
    assert Repo.reload!(headlamp).status == "operational"

    [check] = Check.for_item(drawer)

    assert Enum.map(check.answers, &{&1.text, &1.answer, &1.contents_item_id}) == [
             {"Headlamp 7", :missing, headlamp.id},
             {"SAM splint 1", :here, ctx.splint.id},
             {"Trauma kit 4", :here, ctx.kit.id},
             {"Drawer latches and slides", :ok, nil}
           ]

    headlamp |> Ecto.Changeset.change(title: "Headlamp 7 (blue)") |> Repo.update!()
    {:ok, lv, _html} = live(conn, run_path(team, drawer))
    assert has_element?(lv, "#open-problems", "Missing: Headlamp 7. Used on the Oct 30 search.")
    tap(lv, headlamp, "missing")
    assert has_element?(lv, "#check-inside-#{headlamp.id}-same")
    lv |> element("#check-all-ok") |> render_click()
    lv |> form("#check-form") |> render_submit()

    assert [^problem] =
             drawer |> EquipmentProblem.open_for_item() |> Enum.map(&%{&1 | check: problem.check})
  end

  test "Missing with the box takes the container out of service", ctx do
    %{conn: conn, team: team, drawer: drawer, headlamp: headlamp} = ctx

    RecordsStub.stub(fn _method, _path, _body -> {200, %{"id" => 300}} end, %{
      "/equipment/300" => %{"id" => 300, "status" => "OPERATIONAL"}
    })

    {:ok, lv, _html} = live(conn, run_path(team, drawer))
    tap(lv, headlamp, "missing")

    assert has_element?(
             lv,
             "#check-inside-#{headlamp.id}",
             "Take Rescue 1 · Drawer 3 out of service"
           )

    lv |> element("#check-all-ok") |> render_click()

    lv
    |> form("#check-form", %{contents_out: %{"#{headlamp.id}" => "true"}})
    |> render_submit()
    |> follow_redirect(conn)

    assert_received {:records, "PATCH", "/equipment/300", %{"status" => "UNSERVICEABLE"}}
    refute_received {:records, "PATCH", "/equipment/302", _body}
  end

  test "every contents line needs Here or Missing", ctx do
    %{conn: conn, team: team, drawer: drawer, splint: splint} = ctx
    {:ok, lv, _html} = live(conn, run_path(team, drawer))
    lv |> form("#check-form") |> render_submit()
    assert has_element?(lv, "#check-inside-#{splint.id}", "Select Here or Missing.")
    assert Check.for_item(drawer) == []
  end

  test "a barcode of an item inside marks it Here; one elsewhere changes nothing (DW3)", ctx do
    %{conn: conn, team: team, drawer: drawer, splint: splint} = ctx
    {:ok, lv, _html} = live(conn, run_path(team, drawer))

    render_hook(lv, "scanned", %{"code" => " sf0412 "})
    assert has_element?(lv, "#check-barcode-scanner-result", "SAM splint 1 is here.")
    assert has_element?(lv, ~s(#check-inside-#{splint.id}-here[aria-pressed="true"]))
    assert has_element?(lv, "#check-inside-#{splint.id}-about", "SF0412 · Scanned")

    render_hook(lv, "scanned", %{"code" => "SF0500"})
    assert has_element?(lv, "#check-barcode-scanner-result", "Headlamp 9 is in Hall.")
    refute has_element?(lv, ~s(#check-inside-#{ctx.headlamp.id} [aria-pressed="true"]))
    refute has_element?(lv, ~s(#check-inside-#{ctx.kit.id} [aria-pressed="true"]))

    render_hook(lv, "scanned", %{"code" => "LOST1"})

    assert has_element?(
             lv,
             "#check-barcode-scanner-result",
             "Old radio is lost, so this check doesn't list it."
           )

    render_hook(lv, "scanned", %{"code" => "nope"})
    assert has_element?(lv, "#check-barcode-scanner-result", "No item has the barcode nope.")
  end

  test "a save after the copy's contents changed saves nothing and lists them again", ctx do
    %{conn: conn, team: team, drawer: drawer, headlamp: headlamp} = ctx
    {:ok, lv, _html} = live(conn, run_path(team, drawer))
    lv |> element("#check-all-ok") |> render_click()
    headlamp |> Ecto.Changeset.change(d4h_container_id: nil) |> Repo.update!()
    lv |> form("#check-form") |> render_submit()

    assert has_element?(lv, "#flash-error", "What D4H says is in Rescue 1 · Drawer 3 changed")
    refute has_element?(lv, "#check-inside-#{headlamp.id}")
    assert Check.for_item(drawer) == []
  end

  test "an item with nothing inside says so", ctx do
    %{conn: conn, team: team} = ctx
    empty = equipment_item_fixture(team, %{title: "Drawer 4", d4h_kind_id: 88})
    {:ok, lv, _html} = live(conn, run_path(team, empty))
    assert has_element?(lv, "#check-contents", "Nothing is inside Drawer 4.")
  end
end
