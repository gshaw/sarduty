defmodule App.ViewModel.EquipmentBatchStartFormViewModel do
  use App, :view_model

  alias App.Field
  alias App.Model.EquipmentBatchSetup
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentPlace

  # Where to start a batch (#1224): its name, and where it starts, "place:<D4H id>",
  # "item:<D4H id>", or "new" for `new_place`, a place the batch adds.
  @primary_key false
  embedded_schema do
    field :name, Field.TrimmedString
    field :start, :string
    field :new_place, Field.TrimmedString
  end

  def changeset(%__MODULE__{} = form, params, places \\ []) do
    form
    |> cast(params, [:name, :start, :new_place])
    |> validate_required([:name], message: "Enter a name.")
    |> validate_length(:name, max: 80)
    |> validate_required([:start], message: "Choose where it is.")
    |> validate_format(:start, ~r/\A(new|(place|item):\d+)\z/, message: "Choose where it is.")
    |> validate_new_place(places)
  end

  defp validate_new_place(changeset, places) do
    if get_field(changeset, :start) == "new" do
      changeset
      |> validate_required([:new_place], message: "Enter the new place.")
      |> validate_length(:new_place, max: 100)
      |> validate_change(:new_place, &not_a_place(&1, &2, places))
    else
      changeset
    end
  end

  defp not_a_place(field, title, places) do
    key = EquipmentBatchSetup.title_key(title)

    if Enum.any?(places, &(EquipmentBatchSetup.title_key(&1.title) == key)),
      do: [{field, "#{title} is a place already. Choose it from the list."}],
      else: []
  end

  @doc "Where it is's options: the team's places, its items in use, then a new place."
  def starts(places, items) do
    places =
      for %EquipmentPlace{} = place <- places, do: {place.title, "place:#{place.d4h_location_id}"}

    items =
      for %EquipmentItem{} = item <- items,
          item.status in ["operational", "unserviceable"],
          do: {item.title, "item:#{item.d4h_equipment_id}"}

    Enum.reject(
      [{"Places", places}, {"Inside an item", items}, {"Add a place…", "new"}],
      &(elem(&1, 1) == [])
    )
  end
end
