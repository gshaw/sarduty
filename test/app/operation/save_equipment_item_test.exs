defmodule App.Operation.SaveEquipmentItemTest do
  use ExUnit.Case, async: true

  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentItem
  alias App.Operation.SaveEquipmentItem
  alias App.ViewModel.EquipmentItemFormViewModel

  @tz "America/Vancouver"

  @radio %EquipmentItem{
    d4h_equipment_id: 30,
    title: "Radio 1",
    item_type: "equipment",
    status: "operational",
    brand: "Motorola",
    model: "APX 900",
    barcode: "R1",
    member: nil
  }

  defp plan(changes, service \\ :records) do
    values = @radio |> EquipmentItemFormViewModel.from_item(@tz) |> Map.merge(changes)
    SaveEquipmentItem.plan(@radio, values, @tz, service)
  end

  describe "plan/4 on a Records team (#1142)" do
    test "a new model sends its brand too, and a new brand its model" do
      assert %ChangeSetRow{action: :update_equipment_item, new_value: new, old_value: old} =
               plan(%{model: "APX 8000"})

      assert new == %{"brand" => "Motorola", "model" => "APX 8000"}
      assert old == %{"brand" => "Motorola", "model" => "APX 900"}

      assert %ChangeSetRow{new_value: %{"brand" => "Kenwood", "model" => "APX 900"}} =
               plan(%{brand: "Kenwood"})
    end

    test "a barcode change sends neither, and a change of case only is no change" do
      assert %ChangeSetRow{new_value: %{"barcode" => "R2"} = new} = plan(%{barcode: "R2"})
      assert map_size(new) == 1
      assert plan(%{brand: "motorola", model: "apx 900"}) == :unchanged
    end

    test "a D4H team's save never sends them" do
      assert %ChangeSetRow{new_value: new} = plan(%{brand: "Kenwood", barcode: "R2"}, :d4h)
      assert new == %{"barcode" => "R2"}
    end
  end
end
