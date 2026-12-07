defmodule App.ViewModel.EquipmentRetireFormViewModel do
  use App, :view_model

  @primary_key false
  embedded_schema do
    field :retired_on, :date
    field :d4h_retired_reason_id, :integer
    field :note, :string
    field :today, :date
    field :reason_ids, {:array, :integer}, default: []
  end

  def new(today, reason_ids),
    do: %__MODULE__{retired_on: today, today: today, reason_ids: reason_ids}

  def changeset(%__MODULE__{} = form, params \\ %{}) do
    form
    |> cast(params, [:retired_on, :d4h_retired_reason_id, :note])
    |> validate_required([:retired_on], message: "Enter today or an earlier day.")
    |> validate_not_later()
    |> validate_inclusion(:d4h_retired_reason_id, form.reason_ids,
      message: "Choose a reason from the list."
    )
    |> update_change(:note, &blank_to_nil/1)
  end

  defp validate_not_later(changeset) do
    retired_on = get_field(changeset, :retired_on)

    if retired_on && Date.after?(retired_on, changeset.data.today),
      do: add_error(changeset, :retired_on, "Enter today or an earlier day."),
      else: changeset
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(note), do: if(String.trim(note) == "", do: nil, else: note)

  # :insert, not :validate, so a failed save shows the error summary.
  def validate(form, params), do: form |> changeset(params) |> apply_action(:insert)
end
