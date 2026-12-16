defmodule Web.EquipmentBatchScanLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import App.EquipmentBatchFixtures
  import Phoenix.LiveViewTest

  alias App.Model.EquipmentBatchFlag
  alias App.Repo

  setup %{conn: conn} do
    context = batch_team_fixture()
    context = Map.merge(context, truck_fixture(context))
    base = "/teams/#{context.team.subdomain}/equipment/batches/#{context.batch.id}"
    conn = log_in_user(conn, context.crew.user)
    {:ok, lv, _html} = live(conn, base <> "/scan?in=draft-#{context.l1.id}")
    Map.merge(context, %{conn: conn, base: base, lv: lv})
  end

  test "a label on something directly in here opens it (R8)", %{lv: lv} = context do
    render_hook(lv, "scanned", %{"code" => "cr-103"})
    assert_redirect(lv, context.base <> "/items/#{context.radio_case.id}")
  end

  test "a free label starts an item here, with its barcode filled", %{lv: lv} = context do
    render_hook(lv, "scanned", %{"code" => " CR-150 "})
    {path, _flash} = assert_redirect(lv)
    assert path == context.base <> "/items/new?in=draft-#{context.l1.id}&code=CR-150"
    {:ok, form, _html} = live(context.conn, path)
    assert has_element?(form, ~s(#form_barcode[value="CR-150"]))
    assert page_title(form) =~ "Add to L1 · Front left"
  end

  test "one deeper in the batch, or somewhere else, stops", %{lv: lv} = context do
    render_hook(lv, "scanned", %{"code" => "CR-104"})
    assert has_element?(lv, "#code-conflict-draft", "Radio 5")
    refute has_element?(lv, "#flag-location")
    lv |> element("#scan-another") |> render_click()

    equipment_item_fixture(context.team, %{
      title: "Radio 2",
      barcode: "CR-003",
      location_title: "Yard"
    })

    render_hook(lv, "scanned", %{"code" => "CR-003"})
    assert has_element?(lv, "#code-conflict", "Radio 2")
    assert has_element?(lv, ~s(#cancel-conflict[href="#{context.base}/items/#{context.l1.id}"]))
    lv |> element("#flag-location") |> render_click()
    assert_redirect(lv, context.base <> "/items/#{context.l1.id}")
    assert [%{title: "Radio 2", recorded_place: "Yard"}] = Repo.all(EquipmentBatchFlag)
  end

  test "Type code works with no camera", %{lv: lv} = context do
    render_hook(lv, "scan_failed", %{})
    assert has_element?(lv, "#scan-failed")
    lv |> element("#type-code") |> render_click()
    lv |> form("#code-form", %{code: "CR-103"}) |> render_submit()
    assert_redirect(lv, context.base <> "/items/#{context.radio_case.id}")
  end

  test "a code it can't read says so and stays", %{lv: lv} do
    for code <- ["", "  ", String.duplicate("9", 81), <<0, 1>>] do
      render_hook(lv, "scanned", %{"code" => code})
      assert has_element?(lv, "#scan-error")
    end

    assert_push_event(lv, "scan-sound", %{sound: :error})
  end
end
