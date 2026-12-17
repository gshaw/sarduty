defmodule App.Operation.ChangeEquipmentBrandTest do
  use ExUnit.Case, async: true

  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
  alias App.Operation.ChangeEquipmentBrand
  alias App.Operation.ChangeEquipmentModel

  defp brand(id, title, attrs \\ []),
    do: struct!(%EquipmentBrand{d4h_brand_id: id, title: title}, attrs)

  defp model(id, brand_id, title, attrs \\ []),
    do: struct!(%EquipmentModel{d4h_model_id: id, d4h_brand_id: brand_id, title: title}, attrs)

  defp item(brand_id, model_id),
    do: %EquipmentItem{d4h_brand_id: brand_id, d4h_model_id: model_id}

  defp lists(attrs \\ %{}) do
    Map.merge(
      %{
        brands: [brand(1, "Motorola"), brand(2, "Motorolla"), brand(3, "Garmin")],
        models: [
          model(10, 1, "APX 900"),
          model(11, 1, "APX 6000"),
          model(20, 2, "apx 900"),
          model(21, 2, "XR")
        ],
        items: [item(1, 10), item(1, 10), item(2, 20)]
      },
      attrs
    )
  end

  defp motorolla, do: brand(2, "Motorolla")

  test "on D4H, a rename onto another brand merges each shared model first, then the brand" do
    assert {:merge, %EquipmentBrand{d4h_brand_id: 1}, rows} =
             ChangeEquipmentBrand.plan_rename(motorolla(), "motorola", lists(), :d4h)

    assert [
             %ChangeSetRow{
               action: :merge_equipment_model,
               d4h_record_id: 20,
               new_value: %{"d4h_destination_id" => 10, "title" => "APX 900"}
             },
             %ChangeSetRow{
               action: :merge_equipment_brand,
               d4h_record_id: 2,
               old_value: %{"title" => "Motorolla"},
               new_value: %{"d4h_destination_id" => 1, "title" => "Motorola"}
             }
           ] = rows
  end

  test "on Records, the brand merge alone joins shared models" do
    assert {:merge, _destination, [%ChangeSetRow{action: :merge_equipment_brand}]} =
             ChangeEquipmentBrand.plan_rename(motorolla(), "Motorola", lists(), :records)
  end

  test "changing only the case renames, and the same name changes nothing" do
    assert {:rename, [row]} =
             ChangeEquipmentBrand.plan_rename(motorolla(), "MOTOROLLA", lists(), :d4h)

    assert %{action: :rename_equipment_brand, d4h_record_id: 2} = row
    assert row.new_value == %{"title" => "MOTOROLLA"}
    assert ChangeEquipmentBrand.plan_rename(motorolla(), "Motorolla", lists(), :d4h) == :unchanged
  end

  test "the warning names the items, the merge, and each shared model" do
    destination = brand(1, "Motorola")

    assert ChangeEquipmentBrand.merge_warning(motorolla(), destination, lists()) ==
             "Motorola is already a brand. Saving moves Motorolla's 1 item to Motorola and " <>
               "deletes Motorolla. Its apx 900 joins Motorola's APX 900."

    garmin = brand(3, "Garmin")

    assert ChangeEquipmentBrand.merge_warning(garmin, destination, lists()) ==
             "Motorola is already a brand. Saving moves Garmin's 0 items to Motorola and " <>
               "deletes Garmin."
  end

  test "the organization's brands and models are never changed" do
    owned = lists(%{brands: [brand(1, "Motorola", organization_owned: true), motorolla()]})

    assert ChangeEquipmentBrand.plan_rename(motorolla(), "Motorola", owned, :d4h) ==
             {:error, "Motorola belongs to your organization. Choose another name."}

    owned_brand = brand(1, "Motorola", organization_owned: true)

    assert {:error, _text} =
             ChangeEquipmentBrand.plan_rename(owned_brand, "Motorola Solutions", owned, :d4h)

    owned_model =
      lists(%{models: [model(10, 1, "APX 900"), model(20, 2, "XR", organization_owned: true)]})

    assert {:error, _text} =
             ChangeEquipmentBrand.plan_rename(motorolla(), "Motorola", owned_model, :d4h)

    unused = brand(3, "Garmin")
    with_owned = lists(%{models: [model(30, 3, "eTrex", organization_owned: true)]})
    assert ChangeEquipmentBrand.delete_blocker(unused, with_owned) == :owned
    assert {:error, _text} = ChangeEquipmentBrand.plan_delete(unused, with_owned)
  end

  test "an unused brand's delete takes its models first; one with an item is refused" do
    garmin = brand(3, "Garmin")

    unused =
      lists(%{models: [model(31, 3, "eTrex"), model(30, 3, "Astro")], items: [item(1, 10)]})

    assert {:ok, rows} = ChangeEquipmentBrand.plan_delete(garmin, unused)

    assert Enum.map(rows, &{&1.action, &1.d4h_record_id}) == [
             {:delete_equipment_model, 30},
             {:delete_equipment_model, 31},
             {:delete_equipment_brand, 3}
           ]

    assert ChangeEquipmentBrand.delete_blocker(motorolla(), lists()) == :in_use

    assert ChangeEquipmentBrand.plan_delete(motorolla(), lists()) ==
             {:error,
              "Motorolla has 1 item, so it cannot be deleted. Rename it to another brand's name to merge the two."}

    apx_900 = model(10, 1, "APX 900")

    assert ChangeEquipmentModel.plan_delete(apx_900, lists()) ==
             {:error,
              "APX 900 has 2 items, so it cannot be deleted. Rename it to another model's name to merge the two."}
  end

  test "a model renamed onto another of its brand merges; onto another brand's, it renames" do
    apx_6000 = model(11, 1, "APX 6000")

    assert {:merge, %EquipmentModel{d4h_model_id: 10}, %ChangeSetRow{} = row} =
             ChangeEquipmentModel.plan_rename(apx_6000, "apx 900", lists())

    assert row.action == :merge_equipment_model
    assert row.new_value == %{"d4h_destination_id" => 10, "title" => "APX 900"}

    assert {:rename, %ChangeSetRow{action: :rename_equipment_model}} =
             ChangeEquipmentModel.plan_rename(apx_6000, "XR", lists())

    assert ChangeEquipmentModel.merge_warning(
             apx_6000,
             model(10, 1, "APX 900"),
             brand(1, "Motorola"),
             lists()
           ) ==
             "APX 900 is already a Motorola model. Saving moves APX 6000's 0 items to APX 900 " <>
               "and deletes APX 6000."
  end

  test "a model with an item, or the organization's, can't be deleted" do
    used = model(10, 1, "APX 900")
    unused = model(11, 1, "APX 6000")
    owned = model(11, 1, "APX 6000", organization_owned: true)

    assert ChangeEquipmentModel.delete_blocker(used, lists()) == :in_use
    assert ChangeEquipmentModel.delete_blocker(unused, lists()) == nil
    assert ChangeEquipmentModel.delete_blocker(owned, lists()) == :owned
    assert {:error, _text} = ChangeEquipmentModel.plan_rename(owned, "X", lists())
  end
end
