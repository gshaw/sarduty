defmodule App.ViewModel.EquipmentItemFormViewModelTest do
  use ExUnit.Case, async: true

  alias App.Model.EquipmentItem
  alias App.ViewModel.EquipmentItemFormViewModel

  @items [
    %EquipmentItem{brand: "Motorola", model: "APX 900"},
    %EquipmentItem{brand: "motorola", model: "APX 900"},
    %EquipmentItem{brand: "Motorola", model: "APX 6000"},
    %EquipmentItem{brand: "Kenwood", model: "NX-5300"},
    %EquipmentItem{brand: nil, model: nil},
    %EquipmentItem{brand: " ", model: ""}
  ]

  test "brands lists each brand once, most used first" do
    assert EquipmentItemFormViewModel.brands(@items) == ["Motorola", "Kenwood"]
  end

  test "models lists the typed brand's models, in any case" do
    assert EquipmentItemFormViewModel.models(@items, " MOTOROLA ") == ["APX 900", "APX 6000"]
  end

  test "models lists every model before a brand is typed" do
    assert EquipmentItemFormViewModel.models(@items, "") == ["APX 900", "APX 6000", "NX-5300"]
    assert EquipmentItemFormViewModel.models(@items, nil) == ["APX 900", "APX 6000", "NX-5300"]
  end

  test "notes that aren't text are a field error" do
    form = EquipmentItemFormViewModel.from_item(nil, "America/Vancouver")
    params = %{"title" => "Radio", "notes" => %{"a" => "b"}}

    assert {:error, changeset} = EquipmentItemFormViewModel.validate(form, params)
    assert {"is invalid", _} = changeset.errors[:notes]
  end
end
