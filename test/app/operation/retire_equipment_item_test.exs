defmodule App.Operation.RetireEquipmentItemTest do
  use ExUnit.Case, async: true

  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentRetiredReason
  alias App.Operation.RetireEquipmentItem
  alias App.ViewModel.EquipmentRetireFormViewModel

  @tz "America/Vancouver"
  @truck %EquipmentItem{d4h_equipment_id: 30, title: "Truck 1", status: "operational"}
  @expired %EquipmentRetiredReason{d4h_retired_reason_id: 17, title: "Expired"}

  defp form(params) do
    ~D[2026-12-07]
    |> EquipmentRetireFormViewModel.new([17, 18])
    |> EquipmentRetireFormViewModel.validate(params)
  end

  test "a retire keeps the day's start on the team's clock, the reason, and the note" do
    {:ok, values} =
      form(%{"retired_on" => "2026-12-03", "d4h_retired_reason_id" => "17", "note" => "Cracked"})

    assert RetireEquipmentItem.plan(@truck, values, @expired, @tz) == %ChangeSetRow{
             action: :retire_equipment_item,
             d4h_record_id: 30,
             old_value: %{"status" => "operational"},
             new_value: %{
               "retired_at" => "2026-12-03T07:00:00Z",
               "d4h_retired_reason_id" => 17,
               "reason" => "Expired",
               "note" => "Cracked"
             }
           }
  end

  test "a blank note and no reason aren't sent" do
    {:ok, values} = form(%{"retired_on" => "2026-12-07", "note" => " \n "})

    assert RetireEquipmentItem.plan(@truck, values, nil, @tz).new_value ==
             %{"retired_at" => "2026-12-07T07:00:00Z"}
  end

  test "a later day, no day, or another team's reason is refused" do
    assert {:error, changeset} = form(%{"retired_on" => "2026-12-08"})
    assert {"Enter today or an earlier day.", _} = changeset.errors[:retired_on]

    assert {:error, changeset} = form(%{"retired_on" => ""})
    assert {"Enter today or an earlier day.", _} = changeset.errors[:retired_on]

    assert {:error, changeset} =
             form(%{"retired_on" => "2026-12-07", "d4h_retired_reason_id" => "99"})

    assert changeset.errors[:d4h_retired_reason_id]
  end

  test "a return makes it In service" do
    gps = %{@truck | status: "retired"}

    assert RetireEquipmentItem.return_plan(gps) == %ChangeSetRow{
             action: :return_equipment_item,
             d4h_record_id: 30,
             old_value: %{"status" => "retired"},
             new_value: %{"status" => "operational"}
           }
  end

  test "the items inside count at any depth" do
    items = [
      @truck,
      %EquipmentItem{d4h_equipment_id: 31, d4h_container_id: 30},
      %EquipmentItem{d4h_equipment_id: 32, d4h_container_id: 31},
      %EquipmentItem{d4h_equipment_id: 33, d4h_container_id: 32},
      %EquipmentItem{d4h_equipment_id: 34}
    ]

    assert items |> EquipmentItem.inside(@truck) |> Enum.map(& &1.d4h_equipment_id) ==
             [31, 32, 33]

    assert EquipmentItem.inside(items, %EquipmentItem{d4h_equipment_id: 34}) == []
  end
end
