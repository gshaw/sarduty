defmodule App.Operation.ChangeEquipmentCategoryTest do
  use ExUnit.Case, async: true

  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentKind
  alias App.Operation.ChangeEquipmentCategory
  alias App.ViewModel.EquipmentNameFormViewModel

  defp kind(id, title, attrs \\ []),
    do: struct!(%EquipmentKind{d4h_kind_id: id, title: title, item_type: "equipment"}, attrs)

  defp radio, do: kind(1, "Radio")
  defp rope, do: kind(2, "Rope", organization_owned: true)

  defp lists(items \\ []) do
    %{kinds: [kind(1, "Radio"), kind(2, "Rope", organization_owned: true)], items: items}
  end

  test "a Records team adds a category with only its name and type" do
    values = %EquipmentNameFormViewModel{title: "Truck", item_type: "vehicle"}

    assert ChangeEquipmentCategory.plan_add(values, lists(), :records) ==
             {:ok,
              %ChangeSetRow{
                action: :create_equipment_kind,
                old_value: %{},
                new_value: %{"title" => "Truck", "item_type" => "vehicle"}
              }}

    assert ChangeEquipmentCategory.plan_add(%{values | title: "radio"}, lists(), :records) ==
             {:error, :title, "Another category is called Radio."}

    assert ChangeEquipmentCategory.plan_add(values, lists(), :d4h) ==
             {:error, "Add a category in D4H."}
  end

  test "a rename refuses a taken name, the organization's included, and never changes theirs" do
    assert {:ok, %ChangeSetRow{action: :rename_equipment_kind, d4h_record_id: 1} = row} =
             ChangeEquipmentCategory.plan_rename(radio(), "Radios", lists())

    assert row.new_value == %{"title" => "Radios"}

    assert ChangeEquipmentCategory.plan_rename(radio(), "rope", lists()) ==
             {:error, :title, "Another category is called Rope."}

    assert {:error, "Rope belongs to your organization. Change it there."} =
             ChangeEquipmentCategory.plan_rename(rope(), "Ropes", lists())

    assert {:error, _text} = ChangeEquipmentCategory.plan_delete(rope(), lists())
  end

  test "a category any item has, retired ones too, can't be deleted" do
    retired = %EquipmentItem{d4h_kind_id: 1, status: "retired"}

    assert ChangeEquipmentCategory.plan_delete(radio(), lists([retired])) ==
             {:error,
              "Radio has 1 item, so it cannot be deleted. Give each item another category first."}

    assert {:ok, %ChangeSetRow{action: :delete_equipment_kind, d4h_record_id: 1}} =
             ChangeEquipmentCategory.plan_delete(radio(), lists())
  end
end
