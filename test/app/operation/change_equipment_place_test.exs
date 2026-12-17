defmodule App.Operation.ChangeEquipmentPlaceTest do
  use ExUnit.Case, async: true

  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentPlace
  alias App.Operation.ChangeEquipmentPlace

  defp place(id, title), do: %EquipmentPlace{d4h_location_id: id, title: title}

  defp lists(items \\ []), do: %{places: [place(1, "Hall"), place(2, "Truck bay")], items: items}

  defp truck_bay, do: place(2, "Truck bay")

  test "a name another place has, in any case, is refused" do
    assert ChangeEquipmentPlace.plan_rename(truck_bay(), "hall", lists()) ==
             {:error, "Another place is called Hall."}

    assert {:ok, %ChangeSetRow{action: :rename_equipment_place, d4h_record_id: 2} = row} =
             ChangeEquipmentPlace.plan_rename(truck_bay(), "TRUCK BAY", lists())

    assert row.new_value == %{"title" => "TRUCK BAY"}
  end

  test "a place with an item of any status in it can't be deleted" do
    lost = %EquipmentItem{d4h_location_id: 2, status: "lost", member: nil}

    assert ChangeEquipmentPlace.plan_delete(truck_bay(), lists([lost])) ==
             {:error,
              "Truck bay has 1 item, so it cannot be deleted. Give each item another place first."}

    assert {:ok, %ChangeSetRow{action: :delete_equipment_place, d4h_record_id: 2}} =
             ChangeEquipmentPlace.plan_delete(truck_bay(), lists())
  end
end
