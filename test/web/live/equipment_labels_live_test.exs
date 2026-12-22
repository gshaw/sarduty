defmodule Web.EquipmentLabelsLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.EquipmentLabel
  alias App.Model.EquipmentLabelRun
  alias App.Repo

  setup %{conn: conn} do
    %{team: team, user: user} = user_with_team_fixture(%{team: %{name: "Coast Range SAR"}})
    %{conn: log_in_user(conn, user), team: team}
  end

  defp labels_path(team), do: ~p"/teams/#{team}/equipment/labels"

  defp print(lv, form \\ %{}) do
    lv |> form("#labels-form", form: form) |> render_submit()
    assert_push_event(lv, "download", %{url: url})
    run = EquipmentLabelRun |> Repo.all() |> Enum.max_by(& &1.id) |> Repo.preload(:labels)
    {run, url}
  end

  test "a team admin opens Print labels from Equipment and downloads a sheet (#1224 DW1)", ctx do
    {:ok, equipment, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/equipment")
    assert has_element?(equipment, ~s|#equipment-labels[href="#{labels_path(ctx.team)}"]|)

    {:ok, lv, _html} = live(ctx.conn, labels_path(ctx.team))
    assert has_element?(lv, "#form_prefix[value='CR-']")
    assert has_element?(lv, "#form_first_number[value='101']")
    assert has_element?(lv, "#labels-range", "CR-101 to CR-130 · 1 sheet")
    assert has_element?(lv, "#labels-preview .item-label-team", "Coast Range SAR")

    {run, url} = print(lv, %{prefix: "CR-", first_number: "0101"})

    assert EquipmentLabelRun.codes(run) == Enum.map(101..130, &"CR-0#{&1}")
    assert url == ~p"/teams/#{ctx.team}/equipment/labels/#{run.id}/pdf"
    assert has_element?(lv, "#label-run-#{run.id}", "CR-0101 to CR-0130")
    assert has_element?(lv, "#label-run-#{run.id}", "0 of 30")

    conn = get(ctx.conn, url)
    assert "%PDF" <> _rest = response(conn, 200)
    assert ["application/pdf"] = get_resp_header(conn, "content-type")
    assert [disposition] = get_resp_header(conn, "content-disposition")
    assert disposition =~ "labels-CR-0101.pdf"
  end

  test "a prefix is required, and the number is digits", ctx do
    {:ok, lv, _html} = live(ctx.conn, labels_path(ctx.team))

    html = lv |> form("#labels-form", form: %{prefix: " ", first_number: "1a"}) |> render_submit()

    assert html =~ "Enter a prefix."
    assert html =~ "Enter up to 6 digits."
    refute has_element?(lv, "#labels-preview")
    assert Repo.all(EquipmentLabelRun) == []
  end

  test "the next print skips every reserved code and every item's barcode (#1224 DW2)", ctx do
    equipment_item_fixture(ctx.team, %{barcode: " cr-131", status: "lost"})
    equipment_item_fixture(ctx.team, %{barcode: "CR-133", status: "retired"})
    equipment_item_fixture(ctx.team, %{barcode: "CR-140"})

    {:ok, lv, _html} = live(ctx.conn, labels_path(ctx.team))
    {first, _url} = print(lv)

    assert has_element?(lv, "#form_first_number[value='132']")
    assert has_element?(lv, "#labels-skipped", "Skips 2 codes already used or reserved.")

    {second, _url} = print(lv)

    assert EquipmentLabelRun.codes(first) == Enum.map(101..130, &"CR-#{&1}")

    assert EquipmentLabelRun.codes(second) ==
             Enum.map([132 | Enum.to_list(134..139) ++ Enum.to_list(141..163)], &"CR-#{&1}")
  end

  test "two prints from the same page never share a code (#1224 DW2)", ctx do
    {:ok, lv, _html} = live(ctx.conn, labels_path(ctx.team))
    {:ok, other, _html} = live(ctx.conn, labels_path(ctx.team))

    {first, _url} = print(lv, %{prefix: "CR-", first_number: "101"})
    {second, _url} = print(other, %{prefix: "cr-", first_number: "101"})

    assert EquipmentLabelRun.codes(second) == Enum.map(131..160, &"cr-#{&1}")

    first_keys = MapSet.new(first.labels, & &1.code_key)
    assert second.labels |> MapSet.new(& &1.code_key) |> MapSet.disjoint?(first_keys)

    assert_raise Ecto.ConstraintError, fn ->
      Repo.insert!(%EquipmentLabel{
        team_id: ctx.team.id,
        equipment_label_run_id: first.id,
        code: "CR-101 ",
        code_key: "cr-101"
      })
    end
  end

  test "each run is listed with how many are on items, and Download again draws the same codes",
       ctx do
    {:ok, lv, _html} = live(ctx.conn, labels_path(ctx.team))
    {run, url} = print(lv)
    equipment_item_fixture(ctx.team, %{barcode: "cr-105"})

    {:ok, lv, _html} = live(ctx.conn, labels_path(ctx.team))

    assert has_element?(lv, "#label-run-#{run.id}", "1 of 30")
    assert has_element?(lv, ~s|#label-run-download-#{run.id}[href="#{url}"]|)

    assert ctx.team |> EquipmentLabelRun.find!(run.id) |> EquipmentLabelRun.codes() ==
             EquipmentLabelRun.codes(run)

    assert "%PDF" <> _rest = ctx.conn |> get(url) |> response(200)
  end

  test "another team's run is not found", ctx do
    %{team: other, user: other_user} = user_with_team_fixture()
    {:ok, lv, _html} = live(log_in_user(build_conn(), other_user), labels_path(other))
    {run, _url} = print(lv)

    assert_error_sent 404, fn ->
      get(ctx.conn, ~p"/teams/#{ctx.team}/equipment/labels/#{run.id}/pdf")
    end
  end

  test "a member who logs in is refused Print labels", %{conn: conn} do
    %{team: team, user: user} = member_with_login_fixture()
    conn = log_in_user(conn, user)

    assert_raise Web.Status.NotFound, fn -> live(conn, labels_path(team)) end
  end
end
