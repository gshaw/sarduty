defmodule App.ViewData.EquipmentBatchScanTest do
  use App.DataCase, async: true

  import App.DataFixtures
  import App.EquipmentBatchFixtures

  alias App.ViewData.EquipmentBatchScan

  setup do
    context = batch_team_fixture()

    equipment_item_fixture(context.team, %{
      title: "Trailer",
      barcode: "T-1",
      d4h_equipment_id: 501,
      d4h_location_id: 70,
      location_title: "Hall"
    })

    bin = %{title: "Bin", barcode: "B-1", d4h_equipment_id: 502, d4h_container_id: 501}
    equipment_item_fixture(context.team, Map.put(bin, :location_title, nil))
    batch = batch_fixture(context, %{"start" => "item:501"})
    saw = %{"title" => "Saw", "barcode" => "S-1"}
    saw = draft_fixture(context.team, context.crew, batch, :start, saw)
    Map.merge(context, %{saw: saw, tree: tree(context.team, batch)})
  end

  test "opens what's directly there, an item or a draft", %{tree: tree, saw: saw} do
    assert EquipmentBatchScan.read(tree, :start, "b-1") == {:open, {:item, 502}}
    assert EquipmentBatchScan.read(tree, :start, " s-1") == {:open, {:draft, saw.id}}
  end

  test "adds a free code, as read", %{tree: tree} do
    assert EquipmentBatchScan.read(tree, :start, " New-1 ") == {:add, "New-1"}
  end

  test "stops on one that isn't directly there, and flags only an item elsewhere", context do
    %{tree: tree, saw: saw} = context

    assert {:conflict, %{kind: :item, flag?: false}} =
             EquipmentBatchScan.read(tree, :start, "T-1")

    in_bin = {:item, 502}

    assert {:conflict, %{kind: :draft, flag?: false, draft: %{title: "Saw"}}} =
             EquipmentBatchScan.read(tree, in_bin, "S-1")

    assert %{kind: :item, flag?: true} =
             EquipmentBatchScan.conflict(tree, {:draft, saw.id}, "B-1")

    assert EquipmentBatchScan.conflict(tree, :start, "S-1", saw) == nil
  end

  test "can't read a blank, a control character, or something too long", %{tree: tree} do
    for code <- [" ", <<0>>, <<255>>, String.duplicate("9", 81)],
        do: assert(EquipmentBatchScan.read(tree, :start, code) == :unreadable)
  end
end
