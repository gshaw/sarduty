defmodule App.Operation.FlagEquipmentItemTest do
  use App.DataCase, async: true

  import App.DataFixtures
  import App.EquipmentBatchFixtures

  alias App.Model.EquipmentBatchFlag
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.FlagEquipmentItem
  alias App.Repo
  alias App.ViewData.EquipmentBatchTree

  setup do
    context = batch_team_fixture()
    truck = truck_fixture(context)
    sam = member_fixture(context.team, %{name: "Sam Rivera"})

    radio =
      equipment_item_fixture(context.team, %{
        title: "Radio 2",
        barcode: "CR-003",
        member_id: sam.id,
        location_title: nil
      })

    Map.merge(context, %{truck: truck, batch: truck.batch, radio: radio, now: DateTime.utc_now()})
  end

  defp flag(context, place, code),
    do:
      FlagEquipmentItem.call(
        context.team,
        context.crew,
        context.batch.id,
        place,
        code,
        context.now
      )

  test "keeps both places in words, once an item, and adds nothing (DW7)", context do
    %{truck: %{radio_case: radio_case, truck: truck}, radio: radio} = context
    assert {:ok, _flag} = flag(context, {:draft, radio_case.id}, " cr-003 ")

    assert [%EquipmentBatchFlag{title: "Radio 2", code: "CR-003"} = flag] =
             Repo.all(EquipmentBatchFlag)

    assert flag.d4h_equipment_id == radio.d4h_equipment_id
    assert flag.recorded_place == "With Sam Rivera"
    assert flag.found_place == "Hall › Truck 2 › L1 · Front left › Radio case"

    # The case moves; what was found stays as it was seen (DW5).
    %{team: team, crew: crew, batch: batch, now: now} = context

    {:ok, _moved} =
      ChangeEquipmentBatch.move(team, crew, batch.id, radio_case.id, {:draft, truck.id}, now)

    assert Repo.reload!(flag).found_place == flag.found_place
    assert length(team |> tree(batch) |> EquipmentBatchTree.unsent()) == 8
  end

  test "flags no draft, unknown code, or barcode 2 items have", context do
    place = {:draft, context.truck.radio_case.id}
    assert flag(context, place, "CR-101") == {:error, :changed}
    assert flag(context, place, "CR-999") == {:error, :changed}
    equipment_item_fixture(context.team, %{barcode: "CR-003"})
    assert flag(context, place, "CR-003") == {:error, :changed}
  end

  test "flags nothing that's where the copy has it", context do
    item =
      equipment_item_fixture(context.team, %{
        barcode: "CR-050",
        d4h_location_id: 70,
        location_title: "Hall"
      })

    assert flag(context, :start, "CR-050") == {:error, :changed}
    assert {:ok, _flag} = flag(context, {:draft, context.truck.truck.id}, item.barcode)
  end
end
