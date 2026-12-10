defmodule App.ViewModel.EquipmentNameFormViewModel do
  use App, :view_model

  alias App.Field

  @types [{"Equipment", "equipment"}, {"Vehicle", "vehicle"}, {"Supply", "supply"}]

  # Renaming a brand, model, item place, or category, or adding a category with its type
  # (#1149). D4H takes names of 3 to 80 characters.
  @primary_key false
  embedded_schema do
    field :title, Field.TrimmedString
    field :item_type, :string, default: "equipment"
  end

  def types, do: @types

  def changeset(%__MODULE__{} = form, params \\ %{}) do
    form
    |> cast(params, [:title, :item_type])
    |> validate_required([:title], message: "Enter a name.")
    |> validate_length(:title, min: 3, max: 80, message: "Enter a name of 3 to 80 characters.")
    |> validate_inclusion(:item_type, Enum.map(@types, &elem(&1, 1)),
      message: "Choose a type from the list."
    )
  end

  @doc """
  The form's name and values from `params`, `{:ok, values, changeset}`, so a plan's
  refusal can go on the field, or `{:error, changeset}`.
  """
  def check(params) do
    changeset = changeset(%__MODULE__{}, params)

    case apply_action(changeset, :insert) do
      {:ok, values} -> {:ok, values, changeset}
      error -> error
    end
  end

  def name_error(changeset, text),
    do: changeset |> add_error(:title, text) |> Map.put(:action, :insert)
end
