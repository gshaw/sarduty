defmodule App.ViewModel.EquipmentBatchCategoryFormViewModel do
  use App, :view_model

  alias App.Field
  alias App.Model.EquipmentBatchSetup
  alias App.ViewModel.EquipmentItemFormViewModel

  # A category a batch adds (#1224), with the group D4H files it under: "d4h:<id>" for one
  # of D4H's, "new:<id>" for one the batch adds already, or "add" for `new_group`. D4H
  # takes names of 3 to 80 characters for both.
  @primary_key false
  embedded_schema do
    field :title, Field.TrimmedString
    field :item_type, :string, default: "equipment"
    field :group, :string
    field :new_group, Field.TrimmedString
  end

  @name_length "Enter 3 to 80 characters."

  @doc "`taken` is `%{categories: titles, groups: titles}` in D4H or the batch already."
  def changeset(%__MODULE__{} = form, params, taken) do
    form
    |> cast(params, [:title, :item_type, :group, :new_group])
    |> validate_name(:title, taken.categories)
    |> validate_inclusion(
      :item_type,
      Enum.map(EquipmentItemFormViewModel.types(), &elem(&1, 1)),
      message: "Choose a type."
    )
    |> validate_required([:group], message: "Choose a group.")
    |> validate_format(:group, ~r/\A(add|(d4h|new):\d+)\z/, message: "Choose a group.")
    |> then(
      &if get_field(&1, :group) == "add",
        do: validate_name(&1, :new_group, taken.groups),
        else: &1
    )
  end

  defp validate_name(changeset, field, taken) do
    changeset
    |> validate_required([field], message: "Enter a name.")
    |> validate_length(field, min: 3, max: 80, message: @name_length)
    |> validate_change(field, fn ^field, title ->
      key = EquipmentBatchSetup.title_key(title)

      if Enum.any?(taken, &(EquipmentBatchSetup.title_key(&1) == key)),
        do: [{field, "#{title} is on the list already."}],
        else: []
    end)
  end
end
