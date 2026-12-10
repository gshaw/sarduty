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

  test "the next name counts up its trailing number, keeping its width (#1193)" do
    names = %{
      "Helmet 11" => "Helmet 12",
      "Radio-9" => "Radio-10",
      "11" => "12",
      "Helmet 09" => "Helmet 10",
      "Helmet 099" => "Helmet 100",
      "Helmet" => "Helmet"
    }

    for {name, next} <- names, do: assert(EquipmentItemFormViewModel.next_title(name) == next)
  end

  test "the next form keeps what items share and clears what belongs to one (#1193)" do
    values = %EquipmentItemFormViewModel{
      title: "Helmet 11",
      item_type: "equipment",
      status: "unserviceable",
      d4h_kind_id: 7,
      brand: "Black Diamond",
      model: "Half Dome",
      place: "new",
      new_place: "Hall",
      expires_on: ~D[2030-01-01],
      barcode: "H11",
      serial: "S11",
      notes: "Scratched"
    }

    assert EquipmentItemFormViewModel.next(values) == %EquipmentItemFormViewModel{
             values
             | title: "Helmet 12",
               barcode: nil,
               serial: nil,
               notes: nil,
               adding: true
           }
  end

  test "the next form drops a new place's name once another place is chosen" do
    values = %EquipmentItemFormViewModel{title: "Helmet 12", place: "Team", new_place: "Hall"}
    assert %{place: "Team", new_place: nil} = EquipmentItemFormViewModel.next(values)
  end

  test "notes that aren't text are a field error" do
    form = EquipmentItemFormViewModel.from_item(nil, "America/Vancouver")
    params = %{"title" => "Radio", "notes" => %{"a" => "b"}}

    assert {:error, changeset} = EquipmentItemFormViewModel.validate(form, params)
    assert {"is invalid", _} = changeset.errors[:notes]
  end
end
