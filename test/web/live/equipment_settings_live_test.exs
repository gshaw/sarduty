defmodule Web.EquipmentSettingsLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentKind
  alias App.Model.EquipmentModel
  alias App.Model.EquipmentPlace
  alias App.RecordsStub
  alias App.Repo

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture(%{team: %{d4h_access_key: "d4h_key"}})
    %{conn: log_in_user(conn, user), team: team}
  end

  defp brand(team, id, title, attrs \\ %{}) do
    %EquipmentBrand{team_id: team.id, d4h_brand_id: id, title: title}
    |> struct!(attrs)
    |> Repo.insert!()
  end

  defp model(team, id, brand_id, title, attrs \\ %{}) do
    %EquipmentModel{team_id: team.id, d4h_model_id: id, d4h_brand_id: brand_id, title: title}
    |> struct!(attrs)
    |> Repo.insert!()
  end

  defp merge_answer("POST", "/equipment-models/merge", _body), do: {200, %{"id" => 10}}
  defp merge_answer("POST", "/equipment-brands/merge", _body), do: {200, %{"id" => 1}}

  defp category_answer("PATCH", "/equipment-kinds/1", _body), do: {200, %{"id" => 1}}
  defp category_answer("DELETE", "/equipment-kinds/2", _body), do: {200, %{}}

  defp item_answer("POST", "/equipment", body), do: {200, Map.put(body, "id", 71)}
  defp item_answer("PATCH", "/equipment/72", body), do: {200, Map.put(body, "id", 72)}

  defp place(team, id, title),
    do: Repo.insert!(%EquipmentPlace{team_id: team.id, d4h_location_id: id, title: title})

  defp kind(team, id, title, attrs \\ %{}) do
    %EquipmentKind{team_id: team.id, d4h_kind_id: id, title: title, item_type: "equipment"}
    |> struct!(attrs)
    |> Repo.insert!()
  end

  defp texts(lv, selector) do
    lv
    |> render()
    |> Floki.parse_document!()
    |> Floki.find(selector)
    |> Enum.map(&(&1 |> Floki.text() |> String.replace(~r/\s+/, " ") |> String.trim()))
  end

  # Shot D's team: Motorolla is Motorola's typo, and Garmin is on no item.
  defp shot_d(team) do
    for {id, title} <- [
          {1, "Motorola"},
          {2, "Motorolla"},
          {3, "Garmin"},
          {4, "Ford"},
          {5, "Kenwood"},
          {6, "Philips"}
        ],
        do: brand(team, id, title)

    model(team, 10, 1, "APX 900")
    model(team, 11, 1, "APX 6000")
    model(team, 20, 2, "APX 900")

    for _ <- 1..2,
        do:
          equipment_item_fixture(team, %{
            d4h_brand_id: 1,
            brand: "Motorola",
            d4h_model_id: 10,
            model: "APX 900"
          })

    equipment_item_fixture(team, %{
      title: "Radio 3",
      d4h_brand_id: 2,
      brand: "Motorolla",
      d4h_model_id: 20,
      model: "APX 900"
    })

    for {id, title} <- [{4, "Ford"}, {5, "Kenwood"}, {6, "Philips"}],
        do: equipment_item_fixture(team, %{d4h_brand_id: id, brand: title})

    :ok
  end

  test "Equipment shows Equipment settings and Add item on both kinds of team",
       %{conn: conn, team: team} do
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment")

    assert has_element?(
             lv,
             ~s|#equipment-settings[href="/teams/#{team.subdomain}/equipment/settings"]|
           )

    assert has_element?(lv, "#equipment-add")

    %{user: user, team: records} = records_team_with_user_fixture(%{d4h_access_key: "sdr_key"})
    {:ok, lv, _html} = live(log_in_user(conn, user), ~p"/teams/#{records}/equipment")
    assert has_element?(lv, "#equipment-settings", "Equipment settings")
    assert has_element?(lv, "#equipment-add", "Add item")
  end

  test "Brands and models lists every brand by name, with its models and counts",
       %{conn: conn, team: team} do
    shot_d(team)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/settings")

    assert texts(lv, "#brands tr td:first-child") ==
             ["Ford", "Garmin", "Kenwood", "Motorola", "Motorolla", "Philips"]

    motorola = EquipmentBrand.get_by_d4h_id(team, 1)
    assert has_element?(lv, "#brand-#{motorola.id}", "APX 900 (2), APX 6000 (unused)")
    assert has_element?(lv, "#brand-#{motorola.id} td:last-child", "2")
    garmin = EquipmentBrand.get_by_d4h_id(team, 3)
    assert has_element?(lv, "#brand-#{garmin.id} .badge", "Unused")
    assert has_element?(lv, "#brands-elsewhere", "Set an item's brand and model in D4H.")
  end

  test "renaming onto another brand warns, merges, and opens the other brand",
       %{conn: conn, team: team} do
    shot_d(team)
    motorolla = EquipmentBrand.get_by_d4h_id(team, 2)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/brands/#{motorolla.id}/edit")
    assert has_element?(lv, "#rename-form button", "Save brand")

    lv |> form("#rename-form", form: %{title: "motorola"}) |> render_change()

    assert has_element?(
             lv,
             "#merge-warning",
             "Motorola is already a brand. Saving moves Motorolla's 1 item to Motorola and " <>
               "deletes Motorolla. Its APX 900 joins Motorola's APX 900."
           )

    assert has_element?(lv, "#rename-form button", "Merge brands")

    RecordsStub.stub(&merge_answer/3)

    lv |> form("#rename-form", form: %{title: "motorola"}) |> render_submit()
    motorola = EquipmentBrand.get_by_d4h_id(team, 1)
    assert_redirect(lv, ~p"/teams/#{team}/equipment/brands/#{motorola.id}")

    {:ok, page, _html} = live(conn, ~p"/teams/#{team}/equipment/brands/#{motorola.id}")
    assert texts(page, "#models tr td:nth-child(2)") == ["3", "Unused"]
    assert texts(page, "#models tr td:first-child") == ["APX 900", "APX 6000"]
  end

  test "a merge goes only into the brand the form warned about", %{conn: conn, team: team} do
    motorolla = brand(team, 2, "Motorolla")
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/brands/#{motorolla.id}/edit")
    lv |> form("#rename-form", form: %{title: "Motorola"}) |> render_change()
    refute has_element?(lv, "#merge-warning")

    brand(team, 1, "Motorola")
    lv |> form("#rename-form", form: %{title: "Motorola"}) |> render_submit()

    assert has_element?(lv, "#merge-warning", "Motorola is already a brand.")
    assert has_element?(lv, "#rename-form button", "Merge brands")
    assert Repo.all(ChangeSetRow) == []

    team |> EquipmentBrand.get_by_d4h_id(1) |> Repo.delete!()
    lv |> form("#rename-form", form: %{title: "Motorola"}) |> render_submit()
    refute has_element?(lv, "#merge-warning")
    assert has_element?(lv, "#rename-form button", "Save brand")
    assert Repo.all(ChangeSetRow) == []
  end

  test "a save sent before the browser showed the warning merges nothing",
       %{conn: conn, team: team} do
    motorolla = brand(team, 2, "Motorolla")
    brand(team, 1, "Motorola")
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/brands/#{motorolla.id}/edit")
    lv |> form("#rename-form", form: %{title: "Motorola"}) |> render_change()
    assert has_element?(lv, "#merge-warning")

    render_submit(lv, "save", %{"form" => %{"title" => "Motorola"}})
    assert has_element?(lv, "#merge-warning", "Motorola is already a brand.")
    assert Repo.all(ChangeSetRow) == []
  end

  test "a change of case renames, and a name too short is refused", %{conn: conn, team: team} do
    motorolla = brand(team, 2, "Motorolla")
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/brands/#{motorolla.id}/edit")

    html = lv |> form("#rename-form", form: %{title: "MO"}) |> render_submit()
    assert html =~ "Enter a name of 3 to 80 characters."
    html = lv |> form("#rename-form", form: %{title: ""}) |> render_submit()
    assert html =~ "Enter a name."

    RecordsStub.stub(fn "PATCH", "/equipment-brands/2", _body -> {200, %{"id" => 2}} end)
    lv |> form("#rename-form", form: %{title: "MOTOROLLA"}) |> render_change()
    refute has_element?(lv, "#merge-warning")
    lv |> form("#rename-form", form: %{title: "MOTOROLLA"}) |> render_submit()
    assert_received {:records, "PATCH", "/equipment-brands/2", %{"title" => "MOTOROLLA"}}
    assert_redirect(lv, ~p"/teams/#{team}/equipment/brands/#{motorolla.id}")
  end

  test "a brand's page lists its models and items, and deletes only an unused one",
       %{conn: conn, team: team} do
    shot_d(team)
    motorola = EquipmentBrand.get_by_d4h_id(team, 1)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/brands/#{motorola.id}")

    assert has_element?(lv, "#brand-actions #brand-rename", "Rename brand")
    refute has_element?(lv, "#brand-delete[data-confirm]")
    lv |> element("#brand-delete", "Delete brand") |> render_click()
    assert has_element?(lv, "#flash-error", "so it cannot be deleted")
    assert has_element?(lv, "#items tr", "Motorola APX 900")

    for d4h_id <- [10, 11] do
      model = EquipmentModel.get_by_d4h_id(team, d4h_id)
      path = ~p"/teams/#{team}/equipment/models/#{model.id}"
      assert has_element?(lv, ~s|#model-#{model.id} a[href="#{path}"]|, model.title)
    end

    refute has_element?(lv, "#models a", ~r/Rename|Delete/)

    RecordsStub.stub(fn "DELETE", _path, _body -> {200, %{}} end)
    garmin = EquipmentBrand.get_by_d4h_id(team, 3)
    model(team, 30, 3, "eTrex")
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/brands/#{garmin.id}")
    link = lv |> element("#brand-delete") |> render()
    assert link =~ "Delete Garmin? Its unused models go too."
    lv |> element("#brand-delete") |> render_click()
    assert_received {:records, "DELETE", "/equipment-models/30", nil}
    assert_received {:records, "DELETE", "/equipment-brands/3", nil}
    assert_redirect(lv, ~p"/teams/#{team}/equipment/settings")
  end

  test "a brand's headings have no number, and only 6 items or more get the line (#1190)",
       %{conn: conn, team: team} do
    brand = brand(team, 1, "Motorola")
    model(team, 10, 1, "APX 900")
    model(team, 11, 1, "APX 6000")

    for _ <- 1..6,
        do:
          equipment_item_fixture(team, %{
            d4h_brand_id: 1,
            brand: "Motorola",
            d4h_model_id: 10,
            model: "APX 900"
          })

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/brands/#{brand.id}")
    assert has_element?(lv, "#brand-models h2", ~r/^Models$/)
    assert has_element?(lv, "#brand-items h2", ~r/^Items$/)
    assert has_element?(lv, "#brand-items #items-count", "6 items")
    refute has_element?(lv, "#models-count")

    garmin = brand(team, 3, "Garmin")
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/brands/#{garmin.id}")
    assert has_element?(lv, "#brand-items p", "No items have this brand.")
    refute has_element?(lv, "#items-count")
  end

  test "a model renamed onto another of its brand merges, and opens the one that stays",
       %{conn: conn, team: team} do
    shot_d(team)
    apx_6000 = EquipmentModel.get_by_d4h_id(team, 11)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/models/#{apx_6000.id}/edit")
    lv |> form("#rename-form", form: %{title: "apx 900"}) |> render_change()

    assert has_element?(
             lv,
             "#merge-warning",
             "APX 900 is already a Motorola model. Saving moves APX 6000's 0 items to APX 900 and deletes APX 6000."
           )

    assert has_element?(lv, "#rename-form button", "Merge models")
    RecordsStub.stub(fn "POST", "/equipment-models/merge", _body -> {200, %{"id" => 10}} end)
    lv |> form("#rename-form", form: %{title: "apx 900"}) |> render_submit()

    assert_received {:records, "POST", "/equipment-models/merge",
                     %{"originId" => 11, "destinationId" => 10}}

    assert EquipmentModel.get_by_d4h_id(team, 11) == nil
    apx_900 = EquipmentModel.get_by_d4h_id(team, 10)
    assert_redirect(lv, ~p"/teams/#{team}/equipment/models/#{apx_900.id}")
  end

  test "Rename model saves, cancels, and steps back to the model's page",
       %{conn: conn, team: team} do
    shot_d(team)
    apx_900 = EquipmentModel.get_by_d4h_id(team, 10)
    page = ~p"/teams/#{team}/equipment/models/#{apx_900.id}"
    {:ok, lv, _html} = live(conn, page <> "/edit")
    assert has_element?(lv, ~s|.breadcrumbs a[href="#{page}"]|, "APX 900")
    assert has_element?(lv, ~s|#rename-cancel[href="#{page}"]|)

    RecordsStub.stub(fn "PATCH", "/equipment-models/10", _body -> {200, %{"id" => 10}} end)
    lv |> form("#rename-form", form: %{title: "APX 900 XE"}) |> render_submit()
    assert_redirect(lv, page)

    owned = model(team, 40, 1, "XR", %{organization_owned: true})
    owned_page = ~p"/teams/#{team}/equipment/models/#{owned.id}"
    assert {:error, {:live_redirect, %{to: ^owned_page}}} = live(conn, owned_page <> "/edit")
  end

  test "the organization's brands and models show with no Rename or Delete",
       %{conn: conn, team: team} do
    owned = brand(team, 1, "Motorola", %{organization_owned: true})
    typo = brand(team, 2, "Motorolla")
    model(team, 20, 2, "XR", %{organization_owned: true})

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/settings")
    assert has_element?(lv, "#brand-#{owned.id}")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/brands/#{owned.id}")
    refute has_element?(lv, "#brand-rename")
    refute has_element?(lv, "#brand-delete")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/brands/#{typo.id}")
    assert has_element?(lv, "#brand-rename")
    refute has_element?(lv, "#brand-delete")
    xr = EquipmentModel.get_by_d4h_id(team, 20)
    {:ok, page, _html} = live(conn, ~p"/teams/#{team}/equipment/models/#{xr.id}")
    refute has_element?(page, "#model-rename")
    refute has_element?(page, "#model-delete")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/brands/#{typo.id}/edit")
    html = lv |> form("#rename-form", form: %{title: "Motorola"}) |> render_change()
    assert html =~ "Motorola belongs to your organization. Choose another name."
    refute has_element?(lv, "#merge-warning")
    assert has_element?(lv, "#rename-form button", "Save brand")
    html = lv |> form("#rename-form", form: %{title: "Motorola"}) |> render_submit()
    assert html =~ "Motorola belongs to your organization. Choose another name."
    assert Repo.all(ChangeSetRow) == []
  end

  test "Item places counts items in service, and only an empty place has Unused",
       %{conn: conn, team: team} do
    hall = place(team, 1, "Hall")
    bay = place(team, 2, "Truck bay")
    yard = place(team, 3, "Yard")

    equipment_item_fixture(team, %{
      d4h_location_id: 1,
      location_title: "Hall",
      d4h_equipment_id: 50
    })

    equipment_item_fixture(team, %{d4h_container_id: 50, location_title: nil})

    equipment_item_fixture(team, %{
      d4h_location_id: 2,
      location_title: "Truck bay",
      status: "lost"
    })

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/settings/places")
    assert texts(lv, "#places tr td:first-child") == ["Hall", "Truck bay", "Yard"]
    assert has_element?(lv, "#place-#{hall.id} td:last-child", "2")
    assert has_element?(lv, "#place-#{bay.id} td:last-child", "0")
    refute has_element?(lv, "#place-#{bay.id} .badge")
    assert has_element?(lv, "#place-#{yard.id} .badge", "Unused")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/places/#{bay.id}")
    refute has_element?(lv, "#record-delete[data-confirm]")
    lv |> element("#record-delete", "Delete place") |> render_click()
    assert has_element?(lv, "#flash-error", "Truck bay has 1 item, so it cannot be deleted.")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/places/#{bay.id}/edit")
    html = lv |> form("#name-form", form: %{title: "hall"}) |> render_submit()
    assert html =~ "Another place is called Hall."
    assert Repo.all(ChangeSetRow) == []

    RecordsStub.stub(fn "DELETE", "/equipment-locations/3", _body -> {200, %{}} end)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/places/#{yard.id}")
    lv |> element("#record-delete") |> render_click()
    assert_redirect(lv, ~p"/teams/#{team}/equipment/settings/places")
    assert EquipmentPlace.get_by_d4h_id(team, 3) == nil
  end

  test "with no places, a D4H team is sent to Add item alone", %{conn: conn, team: team} do
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/settings/places")
    assert has_element?(lv, "#no-places", "Add a place to an item from Add item.")
    refute has_element?(lv, "#no-places", "Change item")
  end

  test "a renamed place shows on every item in it with no sync", %{conn: conn, team: team} do
    bay = place(team, 2, "Truck bay")
    item = equipment_item_fixture(team, %{d4h_location_id: 2, location_title: "Truck bay"})
    RecordsStub.stub(fn "PATCH", "/equipment-locations/2", _body -> {200, %{"id" => 2}} end)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/places/#{bay.id}/edit")
    lv |> form("#name-form", form: %{title: "Bay 2"}) |> render_submit()
    assert_received {:records, "PATCH", "/equipment-locations/2", %{"title" => "Bay 2"}}
    assert_redirect(lv, ~p"/teams/#{team}/equipment/places/#{bay.id}")
    assert Repo.get!(EquipmentItem, item.id).location_title == "Bay 2"
  end

  test "a place takes a 2-character name, and a blank one is refused",
       %{conn: conn, team: team} do
    bay = place(team, 2, "Truck bay")
    RecordsStub.stub(fn "PATCH", "/equipment-locations/2", _body -> {200, %{"id" => 2}} end)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/places/#{bay.id}/edit")
    html = lv |> form("#name-form", form: %{title: ""}) |> render_submit()
    assert html =~ "Enter a name."
    refute html =~ "3 to 80"

    lv |> form("#name-form", form: %{title: "B1"}) |> render_submit()
    assert_received {:records, "PATCH", "/equipment-locations/2", %{"title" => "B1"}}
    assert_redirect(lv, ~p"/teams/#{team}/equipment/places/#{bay.id}")
  end

  test "Categories lists each with its type and items, retired ones counted",
       %{conn: conn, team: team} do
    radio = kind(team, 1, "radio")
    truck = kind(team, 2, "Truck", %{item_type: "vehicle"})
    rope = kind(team, 3, "Rope", %{organization_owned: true})
    equipment_item_fixture(team, %{d4h_kind_id: 2, status: "retired"})

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/settings/categories")
    assert texts(lv, "#categories tr td:first-child") == ["radio", "Rope", "Truck"]
    assert has_element?(lv, "#category-#{truck.id}", "Vehicle")
    assert has_element?(lv, "#category-#{truck.id} td:last-child", "1")
    assert has_element?(lv, "#category-#{radio.id} .badge", "Unused")
    assert has_element?(lv, "#categories-elsewhere", "Add a category in D4H.")
    refute has_element?(lv, "#category-add")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/categories/#{rope.id}")
    refute has_element?(lv, "#record-rename")
    refute has_element?(lv, "#record-delete")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/categories/#{truck.id}")
    assert has_element?(lv, "#record-rename", "Rename category")
    refute has_element?(lv, "#record-delete[data-confirm]")
    lv |> element("#record-delete", "Delete category") |> render_click()
    assert has_element?(lv, "#flash-error", "so it cannot be deleted")
  end

  test "a D4H team renames and deletes its own categories", %{conn: conn, team: team} do
    radio = kind(team, 1, "Radio")
    item = equipment_item_fixture(team, %{d4h_kind_id: 1, kind: "Radio"})
    spare = kind(team, 2, "Spare")

    RecordsStub.stub(&category_answer/3)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/categories/#{radio.id}/edit")
    lv |> form("#name-form", form: %{title: "Radios"}) |> render_submit()
    assert_received {:records, "PATCH", "/equipment-kinds/1", body}
    assert body == %{"title" => "Radios"}
    assert_redirect(lv, ~p"/teams/#{team}/equipment/categories/#{radio.id}")
    assert Repo.get!(EquipmentItem, item.id).kind == "Radios"

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/categories/#{spare.id}")
    assert lv |> element("#record-delete") |> render() =~ "Delete Spare?"
    lv |> element("#record-delete") |> render_click()
    assert_received {:records, "DELETE", "/equipment-kinds/2", nil}
    assert_redirect(lv, ~p"/teams/#{team}/equipment/settings/categories")
  end

  test "the item page links Brand, Model, and Category to their pages, when the copy has them",
       %{conn: conn, team: team} do
    motorola = brand(team, 1, "Motorola")
    apx_900 = model(team, 10, 1, "APX 900")
    radio = kind(team, 1, "Radio")

    item =
      equipment_item_fixture(team, %{
        d4h_brand_id: 1,
        brand: "Motorola",
        d4h_model_id: 10,
        model: "APX 900",
        d4h_kind_id: 1,
        kind: "Radio"
      })

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}")
    path = ~p"/teams/#{team}/equipment/brands/#{motorola.id}"
    assert has_element?(lv, ~s|#item-brand a[href="#{path}"]|, "Motorola")
    path = ~p"/teams/#{team}/equipment/models/#{apx_900.id}"
    assert has_element?(lv, ~s|#item-model a[href="#{path}"]|, "APX 900")
    path = ~p"/teams/#{team}/equipment/categories/#{radio.id}"
    assert has_element?(lv, ~s|#item-category a[href="#{path}"]|, "Radio")

    other =
      equipment_item_fixture(team, %{
        d4h_brand_id: 9,
        brand: "Kenwood",
        model: "NX",
        d4h_kind_id: 9,
        kind: "Pager"
      })

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{other.id}")
    assert has_element?(lv, "#item-brand", "Kenwood")
    assert has_element?(lv, "#item-category", "Pager")
    refute has_element?(lv, "#item-brand a")
    refute has_element?(lv, "#item-model a")
    refute has_element?(lv, "#item-category a")
  end

  describe "a member (#1250)" do
    setup %{team: team} do
      team = team |> Ecto.Changeset.change(member_logins: true) |> Repo.update!()
      cam = member_fixture(team, %{name: "Cameron Ruiz", d4h_permission: 2})
      user = App.AccountsFixtures.user_fixture(%{email: cam.email})
      hall = place(team, 1, "Hall")
      motorola = brand(team, 1, "Motorola")
      model(team, 10, 1, "APX 900")
      radio = kind(team, 1, "Radio")

      item =
        equipment_item_fixture(team, %{
          title: "Radio 5",
          d4h_location_id: 1,
          location_title: "Hall",
          d4h_brand_id: 1,
          brand: "Motorola",
          d4h_model_id: 10,
          model: "APX 900",
          d4h_kind_id: 1,
          kind: "Radio"
        })

      %{
        team: team,
        as_cam: log_in_user(build_conn(), user),
        hall: hall,
        motorola: motorola,
        radio: radio,
        item: item
      }
    end

    test "opens a place's, a brand's, and a category's page with no Actions (DW2)", ctx do
      %{team: team, item: item} = ctx
      equipment = ~s|.breadcrumbs a[href="#{~p"/teams/#{team}/equipment"}"]|

      for path <- [
            ~p"/teams/#{team}/equipment/places/#{ctx.hall.id}",
            ~p"/teams/#{team}/equipment/brands/#{ctx.motorola.id}"
          ] do
        {:ok, lv, _html} = live(ctx.as_cam, path)
        assert has_element?(lv, "#items-#{item.id}", "Radio 5")
        assert has_element?(lv, equipment, "Equipment")
        refute has_element?(lv, ".breadcrumbs", "Equipment settings")
        refute has_element?(lv, ".content-wrapper aside")

        {:ok, lv, _html} = live(ctx.conn, path)
        assert has_element?(lv, ".breadcrumbs a", "Equipment settings")
        assert has_element?(lv, ".content-wrapper aside")
      end

      {:ok, lv, _html} = live(ctx.as_cam, ~p"/teams/#{team}/equipment/brands/#{ctx.motorola.id}")
      assert has_element?(lv, "#brand-models a", "APX 900")
      refute has_element?(lv, "#brand-actions")

      {:ok, lv, _html} = live(ctx.as_cam, ~p"/teams/#{team}/equipment/categories/#{ctx.radio.id}")
      assert has_element?(lv, "#items-#{item.id}", "Radio 5")
      assert has_element?(lv, "#category-details", "Equipment")
      refute has_element?(lv, "#record-actions")
      refute has_element?(lv, ".breadcrumbs", "Equipment settings")
    end

    test "a member's delete on a place, a brand, or a category deletes nothing", ctx do
      %{team: team} = ctx
      yard = place(team, 2, "Yard")
      garmin = brand(team, 2, "Garmin")
      spare = kind(team, 2, "Spare")
      RecordsStub.stub(fn "DELETE", _path, _body -> {200, %{}} end)

      for path <- [
            ~p"/teams/#{team}/equipment/places/#{yard.id}",
            ~p"/teams/#{team}/equipment/brands/#{garmin.id}",
            ~p"/teams/#{team}/equipment/categories/#{spare.id}"
          ] do
        {:ok, lv, _html} = live(ctx.as_cam, path)
        render_hook(lv, "delete", %{})
      end

      refute_received {:records, "DELETE", _path, _body}
      assert Repo.reload(yard) && Repo.reload(garmin) && Repo.reload(spare)
    end

    test "on an item's page, the trail, the place, Brand, and Category link (DW3)", ctx do
      %{team: team} = ctx
      {:ok, lv, _html} = live(ctx.as_cam, ~p"/teams/#{team}/equipment/#{ctx.item.id}")
      assert has_element?(lv, ~s|.breadcrumbs a[href="#{~p"/teams/#{team}/equipment"}"]|)
      place = ~p"/teams/#{team}/equipment/places/#{ctx.hall.id}"
      assert has_element?(lv, ~s|#item-where a[href="#{place}"]|, "Hall")
      brand = ~p"/teams/#{team}/equipment/brands/#{ctx.motorola.id}"
      assert has_element?(lv, ~s|#item-brand a[href="#{brand}"]|, "Motorola")
      category = ~p"/teams/#{team}/equipment/categories/#{ctx.radio.id}"
      assert has_element?(lv, ~s|#item-category a[href="#{category}"]|, "Radio")
    end
  end

  describe "on a Records team" do
    setup %{conn: conn} do
      %{user: user, team: team} = records_team_with_user_fixture(%{d4h_access_key: "sdr_key"})
      %{conn: log_in_user(conn, user), team: team}
    end

    test "with no brands, the tab says where to set one", %{conn: conn, team: team} do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/settings")
      assert has_element?(lv, "#no-brands", "Set a brand with Add item or Change item.")
    end

    test "Add category sends only its name and type, and Add item offers it at once",
         %{conn: conn, team: team} do
      kind(team, 1, "Radio")
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/settings/categories")
      refute has_element?(lv, "#categories-elsewhere")
      assert has_element?(lv, "#category-add.btn-primary", "Add category")
      assert lv |> render() |> Web.MainButtons.problems() == []

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/categories/new")
      html = lv |> form("#name-form", form: %{title: "radio"}) |> render_submit()
      assert html =~ "Another category is called Radio."
      assert Repo.all(ChangeSetRow) == []

      RecordsStub.stub(fn "POST", "/equipment-kinds", body ->
        {200, Map.merge(body, %{"id" => 44, "owner" => %{"resourceType" => "Team"}})}
      end)

      lv |> form("#name-form", form: %{title: "Truck", item_type: "vehicle"}) |> render_submit()
      assert_received {:records, "POST", "/equipment-kinds", body}
      assert body == %{"title" => "Truck", "type" => "VEHICLE"}
      assert_redirect(lv, ~p"/teams/#{team}/equipment/settings/categories")

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/settings/categories")
      assert has_element?(lv, "#categories", "Truck")
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new")
      assert has_element?(lv, ~s|#form_d4h_kind_id option[value="44"]|, "Truck")
    end

    test "with no categories, the item forms say where to add one, and save nothing",
         %{conn: conn, team: team} do
      item = equipment_item_fixture(team, %{d4h_equipment_id: 70})
      path = ~p"/teams/#{team}/equipment/settings/categories"

      for page <- [~p"/teams/#{team}/equipment/new", ~p"/teams/#{team}/equipment/#{item.id}/edit"] do
        {:ok, lv, _html} = live(conn, page)
        assert texts(lv, "#form_d4h_kind_id option") == [""]

        assert has_element?(
                 lv,
                 "#equipment-item-no-categories",
                 "Add a category in Equipment settings first."
               )

        assert has_element?(lv, ~s|#equipment-item-no-categories a[href="#{path}"]|)

        html = lv |> form("#equipment-item-form", form: %{title: "GPS 1"}) |> render_submit()
        assert html =~ "Choose a category."
      end

      assert Repo.all(ChangeSetRow) == []
    end

    test "Add item sends the category, and Change item a new one, named in History",
         %{conn: conn, team: team} do
      kind(team, 1, "Radio")
      kind(team, 2, "GPS")

      RecordsStub.stub(&item_answer/3)

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/new")

      lv
      |> form("#equipment-item-form", form: %{title: "Radio 9", d4h_kind_id: "1"})
      |> render_submit()

      assert_received {:records, "POST", "/equipment", %{"kindId" => 1}}

      item = equipment_item_fixture(team, %{d4h_equipment_id: 72, d4h_kind_id: 1, kind: "Radio"})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/edit")
      html = lv |> form("#equipment-item-form", form: %{d4h_kind_id: ""}) |> render_submit()
      assert html =~ "Choose a category."
      refute_received {:records, "PATCH", _path, _body}

      lv |> form("#equipment-item-form", form: %{d4h_kind_id: "2"}) |> render_submit()
      assert_received {:records, "PATCH", "/equipment/72", body}
      assert body == %{"kindId" => 2}

      {:ok, history, _html} = live(conn, ~p"/teams/#{team}/equipment/#{item.id}/history")
      assert has_element?(history, "#item-history", "Category changed from Radio to GPS")
    end
  end
end
