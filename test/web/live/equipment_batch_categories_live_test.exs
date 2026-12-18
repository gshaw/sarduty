defmodule Web.EquipmentBatchCategoriesLiveTest do
  use Web.ConnCase

  import App.EquipmentBatchFixtures
  import Phoenix.LiveViewTest

  alias App.EquipmentStub
  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentBatchSetup
  alias App.Repo

  setup %{conn: conn} do
    context = batch_team_fixture()
    batch = batch_fixture(context)
    stub = EquipmentStub.start(context.team)
    path = "/teams/#{context.team.subdomain}/equipment/batches/#{batch.id}/categories"

    Map.merge(context, %{
      conn: log_in_user(conn, context.user),
      batch: batch,
      stub: stub,
      path: path
    })
  end

  defp add(context, params, opts \\ []),
    do:
      draft_fixture(
        context.team,
        context.crew,
        context.batch,
        opts[:in] || :start,
        params,
        Keyword.delete(opts, :in)
      )

  # Radio 5 to 8, scanned in a row, so they're one choice.
  defp radios(context, category \\ "") do
    first = add(context, %{"title" => "Radio 5", "category" => category})

    rest =
      for n <- 6..8,
          do: add(context, %{"title" => "Radio #{n}", "category" => category}, like: first.id)

    [first | rest]
  end

  defp open(context) do
    {:ok, lv, _html} = live(context.conn, context.path)
    lv
  end

  defp settle(lv), do: render_async(lv)
  defp kinds(drafts), do: Enum.map(drafts, &Repo.reload!(&1).d4h_kind_id)

  test "adds groups and categories with none to start from, and the phones can use them (DW10)",
       context do
    lv = open(context)
    assert has_element?(lv, "#no-batch-items")
    refute has_element?(lv, "#save-categories")

    for {title, type, group} <- [
          {"Compartment", "equipment", "add"},
          {"Glow stick", "supply", nil}
        ] do
      lv |> element("#batch-add-category") |> render_click()
      settle(lv)
      group = group || "new:#{Repo.get_by!(EquipmentBatchSetup, kind: :group).id}"

      lv
      |> form("#categories-form", new: %{title: title, item_type: type, group: group})
      |> render_change()

      if group == "add",
        do: lv |> form("#categories-form", new: %{new_group: "Storage"}) |> render_change()

      lv |> element("#save-category") |> render_click()
      assert has_element?(lv, "#batch-new-categories", title)
      refute has_element?(lv, "#batch-add-category-form")
    end

    assert Repo.aggregate(EquipmentBatchSetup, :count) == 3
    assert EquipmentStub.writes(context.stub) == []

    phone = log_in_user(build_conn(), context.crew.user)

    {:ok, form, _html} =
      live(
        phone,
        "/teams/#{context.team.subdomain}/equipment/batches/#{context.batch.id}/items/new"
      )

    assert has_element?(form, "#form_category option", "Compartment")
  end

  test "4 radios take one choice, and an item changed on its own keeps its own", context do
    [five | _rest] = radios = radios(context)
    odd = add(context, %{"title" => "Saw", "category" => "kind:2"})
    lv = open(context)
    assert has_element?(lv, "#row-#{five.id}", "Radio 5 to Radio 8")
    assert has_element?(lv, "#row-#{five.id} td", "4")

    lv |> form("#categories-form", categories: %{five.id => "kind:1"}) |> render_change()
    assert has_element?(lv, "#row-#{five.id} td", "Equipment")
    lv |> form("#categories-form") |> render_submit()
    assert kinds(radios) == [1, 1, 1, 1]
    assert kinds([odd]) == [2]
  end

  test "Add a category in a row adds it to every row waiting on it", context do
    [five | _rest] = radios = radios(context)
    lv = open(context)
    lv |> form("#categories-form", categories: %{five.id => "add"}) |> render_change()
    settle(lv)
    # Saving waits on it, so no row loses its choice.
    lv |> form("#categories-form") |> render_submit()
    assert kinds(radios) == [nil, nil, nil, nil]

    lv |> form("#categories-form", new: %{title: "Handheld", group: "add"}) |> render_change()
    lv |> form("#categories-form", new: %{new_group: "Comms"}) |> render_change()
    lv |> element("#save-category") |> render_click()
    setup = Repo.get_by!(EquipmentBatchSetup, kind: :category)
    assert has_element?(lv, ~s(#category-#{five.id} option[selected][value="new:#{setup.id}"]))
    lv |> form("#categories-form") |> render_submit()
    assert Enum.all?(radios, &(Repo.reload!(&1).category_id == setup.id))
  end

  test "an empty or duplicate name adds nothing, and Cancel drops the choice", context do
    [five | _rest] = radios(context)
    lv = open(context)
    lv |> form("#categories-form", categories: %{five.id => "add"}) |> render_change()
    settle(lv)

    for title <- ["", " RADIO "] do
      lv |> form("#categories-form", new: %{title: title, group: "add"}) |> render_change()
      lv |> element("#save-category") |> render_click()
      assert has_element?(lv, "#batch-add-category-form .field-error")
    end

    lv |> element("#cancel-category") |> render_click()
    refute has_element?(lv, ~s(#category-#{five.id} option[selected][value="add"]))
    assert Repo.aggregate(EquipmentBatchSetup, :count) == 0
  end

  test "an item scanned meanwhile stays, and a stale row saves nothing", context do
    [five | _rest] = radios = radios(context)
    saw = add(context, %{"title" => "Saw"})
    lv = open(context)
    scanned = add(context, %{"title" => "Rope"})
    assert has_element?(lv, "#batch-newer")
    lv |> form("#categories-form", categories: %{five.id => "kind:1"}) |> render_submit()
    assert kinds(radios) == [1, 1, 1, 1]
    assert kinds([scanned]) == [nil]
    assert has_element?(lv, "#row-#{scanned.id}")

    lv |> form("#categories-form", categories: %{five.id => "kind:2"}) |> render_change()
    saw |> Ecto.Changeset.change(version: saw.version + 1) |> Repo.update!()
    lv |> form("#categories-form") |> render_submit()
    assert has_element?(lv, "#flash-error", "The batch changed. Review it again.")
    assert kinds(radios) == [1, 1, 1, 1]
  end

  test "a supply is counted by name and place, and a category change keeps the count (DW11)",
       context do
    l1 = add(context, %{"title" => "L1", "category" => "kind:1"})

    aa =
      add(context, %{"title" => "AA batteries", "category" => "kind:3", "quantity" => "24"},
        in: {:draft, l1.id}
      )

    lv = open(context)
    assert has_element?(lv, "#batch-supplies", "AA batteries in L1")
    assert has_element?(lv, ~s(#quantity-#{aa.id}[value="24"]))

    for bad <- ["0", "1.5", ""] do
      lv |> form("#categories-form", quantities: %{aa.id => bad}) |> render_submit()
      assert has_element?(lv, "#categories-errors"), "took #{inspect(bad)}"
    end

    lv |> form("#categories-form", quantities: %{aa.id => "30"}) |> render_submit()
    assert Repo.reload!(aa).quantity == 30

    lv |> form("#categories-form", categories: %{aa.id => "kind:1"}) |> render_submit()
    assert %{quantity: 30, d4h_kind_id: 1} = Repo.reload!(aa)

    {:ok, review, _html} =
      live(context.conn, String.replace(context.path, "/categories", "/review"))

    assert has_element?(review, "#row-#{aa.id}", "A quantity above 1 needs a Supply category.")
  end

  test "says why the groups couldn't be read, and tries again", context do
    EquipmentStub.answer(context.stub, fn _method, path, _body ->
      if path == "/equipment-categories", do: 403
    end)

    lv = open(context)
    lv |> element("#batch-add-category") |> render_click()
    settle(lv)
    assert has_element?(lv, "#batch-groups-error")
    assert has_element?(lv, "#save-category[disabled]")
    EquipmentStub.answer(context.stub, fn _method, _path, _body -> nil end)
    lv |> element("#read-groups") |> render_click()
    settle(lv)
    refute has_element?(lv, "#save-category[disabled]")
    assert Repo.aggregate(EquipmentBatchItem, :count) == 0
  end
end
