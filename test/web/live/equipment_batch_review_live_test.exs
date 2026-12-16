defmodule Web.EquipmentBatchReviewLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import App.EquipmentBatchFixtures
  import Phoenix.LiveViewTest

  alias App.EquipmentStub
  alias App.Model.EquipmentBatch
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.FlagEquipmentItem
  alias App.Operation.SaveEquipmentBatchPhoto
  alias App.Repo

  setup %{conn: conn} do
    context = batch_team_fixture()
    Map.put(context, :conn, log_in_user(conn, context.user))
  end

  defp open(context, batch) do
    {:ok, lv, _html} = live(context.conn, batch_path(context, batch))
    lv
  end

  defp batch_path(%{team: team}, batch, rest \\ "/review"),
    do: "/teams/#{team.subdomain}/equipment/batches/#{batch.id}#{rest}"

  defp send_button(lv) do
    [attributes] =
      lv
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#send-batch")
      |> LazyHTML.attributes()

    Map.new(attributes)
  end

  defp photo(%{team: team, crew: crew}, batch, draft),
    do:
      {:ok, _photo} =
        SaveEquipmentBatchPhoto.add(
          team,
          crew,
          batch.id,
          draft.id,
          prepared_photo(),
          DateTime.utc_now()
        )

  test "shows the tree with Change and Move on every row, and the flags left out (DW12)",
       context do
    %{team: team, crew: crew} = context
    truck = truck_fixture(context)
    %{batch: batch, radio_case: radio_case, radios: radios} = truck

    for draft <- [truck.truck, radio_case, radio_case, hd(radios)],
        do: photo(context, batch, draft)

    sam = member_fixture(team, %{name: "Sam Rivera"})

    equipment_item_fixture(team, %{
      title: "Radio 2",
      barcode: "CR-003",
      member_id: sam.id,
      d4h_equipment_id: 300
    })

    {:ok, flag} =
      FlagEquipmentItem.call(
        team,
        crew,
        batch.id,
        {:draft, radio_case.id},
        "CR-003",
        DateTime.utc_now()
      )

    lv = open(context, batch)
    assert has_element?(lv, "#batch-counts", "8 new items · 4 photos")
    html = render(lv)
    drafts = Enum.concat([[truck.truck, truck.l1, radio_case], radios, [truck.batteries]])

    order =
      ~r/<tr id="row-(\d+)"/
      |> Regex.scan(html, capture: :all_but_first)
      |> List.flatten()
      |> Enum.map(&String.to_integer/1)

    assert order == Enum.map(drafts, & &1.id)

    for draft <- drafts do
      assert has_element?(
               lv,
               ~s(#change-#{draft.id}[href="#{batch_path(context, batch, "/items/#{draft.id}/edit?back=review")}"])
             )

      assert has_element?(lv, "#move-#{draft.id}")
    end

    headings =
      lv
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("th")
      |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))

    assert Enum.take(headings, 4) == ["Item", "Category", "Barcode", "Serial number"]

    assert has_element?(lv, "#flag-#{flag.id}", "Radio 2")
    assert has_element?(lv, "#flag-#{flag.id}", "Sam Rivera")
    assert has_element?(lv, "#flag-#{flag.id}", "Left out of this batch.")
    refute has_element?(lv, "#batch-review", "Radio 2")

    lv |> element("#fold-#{radio_case.id}") |> render_click()
    refute has_element?(lv, "#row-#{hd(radios).id}")
    assert has_element?(lv, "#row-#{truck.batteries.id}")
    lv |> element("#fold-#{radio_case.id}") |> render_click()
    assert has_element?(lv, "#row-#{hd(radios).id}")
  end

  test "the confirm names up to 3, counts past that, and from 10 asks for a tick (DW12)",
       context do
    for {count, names?, tick?} <- [
          {1, true, false},
          {3, true, false},
          {4, false, false},
          {10, false, true}
        ] do
      batch = batch_fixture(context, %{"name" => "Batch #{count}"})

      for n <- 1..count,
          do:
            draft_fixture(context.team, context.crew, batch, :start, %{
              "title" => "Bag #{n}",
              "category" => "kind:1"
            })

      button = context |> open(batch) |> send_button()
      assert button["data-confirm"] =~ "Bag 1" == names?
      if not names?, do: assert(button["data-confirm"] == "Send #{count} items?")
      assert button["data-confirm-check"] == "I understand this adds #{count} items." == tick?

      assert button["data-confirm-button"] ==
               if(count == 1, do: "Send 1 item", else: "Send #{count} items")
    end
  end

  test "the confirm lists photos and what's new", context do
    truck = truck_fixture(context, %{"start" => "new", "new_place" => "Annex"})
    photo(context, truck.batch, truck.radio_case)

    lines =
      context
      |> open(truck.batch)
      |> send_button()
      |> Map.fetch!("data-confirm-list")
      |> Jason.decode!()

    assert "1 photo." in lines
    assert "New place: Annex." in lines
  end

  test "Send goes to its progress, and a second Send writes nothing more (DW14)", context do
    %{batch: batch} = truck_fixture(context)
    stub = EquipmentStub.start(context.team)
    lv = open(context, batch)
    second = open(context, batch)
    lv |> element("#send-batch") |> render_click()
    assert_redirect(lv, batch_path(context, batch, "/results"))
    wait_for_send(batch)
    sent = length(EquipmentStub.writes(stub))
    assert_redirect(second, batch_path(context, batch, "/results"))
    to = batch_path(context, batch, "/results")
    assert {:error, {:live_redirect, %{to: ^to}}} = live(context.conn, batch_path(context, batch))
    assert Repo.get!(EquipmentBatch, batch.id).status == :sent
    assert length(EquipmentStub.writes(stub)) == sent
  end

  describe "nothing is sent" do
    test "from an empty batch, or one with a row to put right", context do
      stub = EquipmentStub.start(context.team)
      batch = batch_fixture(context)
      lv = open(context, batch)
      assert has_element?(lv, "#send-batch[disabled]")

      bag = draft_fixture(context.team, context.crew, batch, :start, "Bag")
      lv = open(context, batch)
      assert has_element?(lv, "#row-#{bag.id}", "Choose a category.")
      assert has_element?(lv, "#send-batch[disabled]")
      render_click(lv, "send", %{})
      assert EquipmentStub.writes(stub) == []
      assert Repo.get!(EquipmentBatch, batch.id).status == :draft
    end

    test "while someone changes the batch, until it's reviewed again", context do
      %{team: team, crew: crew} = context
      %{batch: batch, batteries: batteries} = truck_fixture(context)
      stub = EquipmentStub.start(team)
      lv = open(context, batch)

      {:ok, _deleted} =
        ChangeEquipmentBatch.delete(team, crew, batch.id, batteries.id, DateTime.utc_now())

      assert has_element?(lv, "#batch-stale", "The batch changed. Review it again.")
      assert has_element?(lv, "#send-batch[disabled]")
      render_click(lv, "send", %{})
      assert EquipmentStub.writes(stub) == []

      lv = open(context, batch)

      {:ok, _moved} =
        ChangeEquipmentBatch.pack(
          team,
          crew,
          batch.id,
          batch_l1(team, batch),
          true,
          DateTime.utc_now()
        )

      lv |> element("#batch-latest") |> render_click()
      refute has_element?(lv, "#batch-stale")
      refute has_element?(lv, "#row-#{batteries.id}")
      assert has_element?(lv, "#send-batch", "Send 7 items")
    end

    test "when a code turns up in D4H, or D4H can't be read whole", context do
      %{team: team} = context
      %{batch: batch, radio_case: radio_case} = truck_fixture(context)
      stub = EquipmentStub.start(team)
      EquipmentStub.answer(stub, fn method, _path, _body -> if method == "GET", do: :short end)
      lv = open(context, batch)
      lv |> element("#send-batch") |> render_click()
      wait_for_send(batch)
      assert EquipmentStub.writes(stub) == []
      lv = open(context, batch)
      assert has_element?(lv, "#batch-send-error")

      EquipmentStub.answer(stub, fn _method, _path, _body -> nil end)

      EquipmentStub.add(stub, "/equipment", %{
        "ref" => "Theirs",
        "barcode" => "cr-103",
        "type" => "EQUIPMENT",
        "status" => "OPERATIONAL"
      })

      lv |> element("#send-batch") |> render_click()
      wait_for_send(batch)
      assert EquipmentStub.writes(stub) == []
      lv = open(context, batch)
      assert has_element?(lv, "#row-#{radio_case.id}", "This barcode is already in use.")
      assert has_element?(lv, "#send-batch[disabled]")
    end
  end

  defp batch_l1(team, batch), do: Enum.find(tree(team, batch).drafts, &(&1.title =~ "L1")).id

  test "a draft whose place is gone can be moved from here", context do
    %{team: team, crew: crew} = context

    equipment_item_fixture(team, %{
      title: "Trailer",
      d4h_equipment_id: 501,
      d4h_location_id: 70,
      location_title: "Hall"
    })

    inside =
      equipment_item_fixture(team, %{
        title: "Bin",
        d4h_equipment_id: 502,
        d4h_container_id: 501,
        location_title: nil
      })

    batch = batch_fixture(context, %{"start" => "item:501"})

    saw =
      draft_fixture(team, crew, batch, {:item, 502}, %{"title" => "Saw", "category" => "kind:1"})

    Repo.delete!(inside)

    lv = open(context, batch)
    assert has_element?(lv, "#send-batch[disabled]")

    href =
      lv
      |> element("#move-#{saw.id}")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("a")
      |> LazyHTML.attribute("href")
      |> hd()

    {:ok, move, _html} = live(context.conn, href)
    move |> form("#batch-move-form", %{to: "start"}) |> render_submit()
    assert_redirect(move, batch_path(context, batch))
    assert %{parent_id: nil, parent_d4h_id: nil} = Repo.reload!(saw)
    refute has_element?(open(context, batch), "#send-batch[disabled]")
  end
end
