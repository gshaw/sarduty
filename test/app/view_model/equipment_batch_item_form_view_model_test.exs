defmodule App.ViewModel.EquipmentBatchItemFormViewModelTest do
  use ExUnit.Case, async: true

  import App.DataCase, only: [errors_on: 1]

  alias App.Model.EquipmentBatchItem
  alias App.ViewModel.EquipmentBatchItemFormViewModel

  @radio %EquipmentBatchItem{
    title: "Helmet 09",
    d4h_kind_id: 1,
    barcode: "H-9",
    serial: "S-9",
    brand: "Petzl",
    model: "Strato",
    quantity: 4,
    expires_on: ~D[2031-03-01],
    notes: "Red"
  }

  defp errors(params, type \\ nil) do
    %EquipmentBatchItemFormViewModel{title: "AA"}
    |> EquipmentBatchItemFormViewModel.changeset(params, type)
    |> errors_on()
  end

  test "next/1 counts the name on, keeps what's alike, and clears the rest (DW8)" do
    assert EquipmentBatchItemFormViewModel.next(@radio) == %EquipmentBatchItemFormViewModel{
             title: "Helmet 10",
             category: "kind:1",
             brand: "Petzl",
             model: "Strato",
             quantity: 1
           }

    assert EquipmentBatchItemFormViewModel.next(%{@radio | title: "Rope"}).title == "Rope"
    added = %{@radio | category_id: 7, d4h_kind_id: nil}
    assert EquipmentBatchItemFormViewModel.next(added).category == "new:7"
  end

  test "a quantity is a whole number, and above 1 only for a supply with no codes (DW11)" do
    for bad <- ["0", "-1", "1.5", "two", " "],
        do:
          assert(%{quantity: ["Enter a whole number, 1 or more."]} = errors(%{"quantity" => bad}))

    assert errors(%{"quantity" => "24"}) == %{}
    assert errors(%{"quantity" => "24"}, "supply") == %{}
    assert %{quantity: [_supply_only]} = errors(%{"quantity" => "24"}, "equipment")

    assert %{barcode: [_], serial: [_]} =
             errors(%{"quantity" => "24", "barcode" => "X", "serial" => "Y"}, "supply")

    assert errors(%{"quantity" => "1", "barcode" => "X"}, "equipment") == %{}
  end

  describe "merge/3" do
    setup do
      %{opened: EquipmentBatchItemFormViewModel.from_draft(@radio)}
    end

    test "takes what only they changed, and keeps what's typed", %{opened: opened} do
      saved = %{opened | notes: "Blue", expires_on: ~D[2032-01-01]}
      params = %{"title" => "Helmet 9", "notes" => "Red", "expires_on" => "2031-03-01"}
      {merged, clashes} = EquipmentBatchItemFormViewModel.merge(params, opened, saved)

      assert merged == %{
               "title" => "Helmet 9",
               "notes" => "Blue",
               "expires_on" => "2032-01-01"
             }

      assert clashes == []
    end

    test "says what they saved when both changed a field", %{opened: opened} do
      saved = %{opened | title: "Their name", notes: nil}
      params = %{"title" => "My name", "notes" => "Mine"}

      assert EquipmentBatchItemFormViewModel.merge(params, opened, saved) ==
               {params, [{"notes", ""}, {"title", "Their name"}]}

      same = %{"title" => "Their name"}

      assert {_params, []} =
               EquipmentBatchItemFormViewModel.merge(same, opened, %{saved | notes: "Red"})
    end
  end
end
