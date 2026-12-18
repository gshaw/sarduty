defmodule App.ViewModel.EquipmentLabelsFormViewModel do
  use App, :view_model

  alias App.Field

  # Print labels (#1224): the prefix every code starts with, never blank, and the first
  # number as typed, so its leading zeros set the width: 0101 prints 0101 to 0130.
  @primary_key false
  embedded_schema do
    field :prefix, Field.TrimmedString
    field :first_number, Field.TrimmedString
  end

  @fields [:prefix, :first_number]

  def changeset(%__MODULE__{} = form, params \\ %{}) do
    form
    |> cast(params, @fields)
    |> validate_required([:prefix], message: "Enter a prefix.")
    |> validate_format(:prefix, ~r/\A[A-Za-z0-9-]+\z/,
      message: "Use letters, numbers, and hyphens."
    )
    |> validate_length(:prefix, max: 8, message: "Use 8 characters or fewer.")
    |> validate_required([:first_number], message: "Enter the first number.")
    |> validate_format(:first_number, ~r/\A\d{1,6}\z/, message: "Enter up to 6 digits.")
  end

  def validate(form, params), do: form |> changeset(params) |> apply_action(:insert)
end
