defmodule App.ViewModel.EquipmentNameFormViewModelTest do
  use ExUnit.Case, async: true

  alias App.ViewModel.EquipmentNameFormViewModel

  defp errors(params, kind) do
    case EquipmentNameFormViewModel.check(params, kind) do
      {:ok, _values, _changeset} ->
        []

      {:error, changeset} ->
        Enum.map(changeset.errors, fn {field, {text, _}} -> {field, text} end)
    end
  end

  test "a place takes a name of 1 or 2 characters, and any length past them" do
    assert errors(%{"title" => "A"}, :place) == []
    assert errors(%{"title" => "B1"}, :place) == []
    assert errors(%{"title" => String.duplicate("a", 120)}, :place) == []
  end

  test "a blank place is the only one refused" do
    assert errors(%{"title" => " "}, :place) == [title: "Enter a name."]
  end

  test "a brand, model, or category takes 3 to 80 characters" do
    for kind <- [:brand, :model, :category] do
      assert errors(%{"title" => "M2"}, kind) == [title: "Enter a name of 3 to 80 characters."]

      assert errors(%{"title" => String.duplicate("a", 81)}, kind) ==
               [title: "Enter a name of 3 to 80 characters."]

      assert errors(%{"title" => "M2/"}, kind) == []
      assert errors(%{"title" => ""}, kind) == [title: "Enter a name."]
    end
  end
end
