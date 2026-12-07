defmodule App.Operation.SaveEquipmentItemTest do
  use ExUnit.Case, async: true

  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentKind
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

  describe "plan/5 on a D4H team (#1149)" do
    @kind %EquipmentKind{d4h_kind_id: 12, title: "Radio", d4h_category_id: 3}

    test "an add has no type, status, blank field, or team place, and keeps its category" do
      values = %{
        EquipmentItemFormViewModel.from_item(nil, @tz)
        | title: "Radio 1",
          item_type: "vehicle",
          d4h_kind_id: 12
      }

      assert %ChangeSetRow{action: :create_equipment_item, new_value: new} =
               SaveEquipmentItem.plan(nil, values, @tz, :d4h, @kind)

      assert new == %{
               "title" => "Radio 1",
               "kind" => "Radio",
               "d4h_kind_id" => 12,
               "d4h_category_id" => 3
             }
    end

    test "an untouched note sent back with a browser's line breaks is no change" do
      item = %{@radio | notes: "Spare battery\rin the lid\n"}
      form = EquipmentItemFormViewModel.from_item(item, @tz)
      params = %{"notes" => "Spare battery\r\nin the lid\r\n", "barcode" => "R2"}
      {:ok, values} = EquipmentItemFormViewModel.validate(form, params, :d4h)

      assert %ChangeSetRow{new_value: new} = SaveEquipmentItem.plan(item, values, @tz, :d4h)
      assert new == %{"barcode" => "R2"}
    end

    test "an untouched note of only spaces and line breaks is no change" do
      item = %{@radio | notes: "  \n "}
      form = EquipmentItemFormViewModel.from_item(item, @tz)
      params = %{"notes" => "  \r\n ", "barcode" => "R2"}
      {:ok, values} = EquipmentItemFormViewModel.validate(form, params, :d4h)

      assert %ChangeSetRow{new_value: new} = SaveEquipmentItem.plan(item, values, @tz, :d4h)
      assert new == %{"barcode" => "R2"}
    end

    test "a change sends status, barcode, and notes, and nothing else" do
      assert %ChangeSetRow{new_value: new} =
               plan(%{notes: "Dented", serial: "9", barcode: "R2"}, :d4h)

      assert new == %{"notes" => "Dented", "barcode" => "R2"}
    end
  end

  describe "a retired item's status (#1149)" do
    test "no save changes it, on either kind of team" do
      retired = %{@radio | status: "retired"}

      for service <- [:records, :d4h] do
        values =
          retired
          |> EquipmentItemFormViewModel.from_item(@tz)
          |> Map.merge(%{status: "lost", barcode: "R2"})

        assert %ChangeSetRow{new_value: %{"barcode" => "R2"} = new} =
                 SaveEquipmentItem.plan(retired, values, @tz, service)

        refute Map.has_key?(new, "status")
      end
    end

    test "without_status/1 drops it, and a row of only a status is no change" do
      row = plan(%{status: "lost", barcode: "R2"})

      assert %ChangeSetRow{new_value: %{"barcode" => "R2"}, old_value: %{"barcode" => "R1"}} =
               SaveEquipmentItem.without_status(row)

      assert %{status: "lost"} |> plan() |> SaveEquipmentItem.without_status() == :unchanged
    end
  end
end
