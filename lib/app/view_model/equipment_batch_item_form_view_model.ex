defmodule App.ViewModel.EquipmentBatchItemFormViewModel do
  use App, :view_model

  alias App.Field
  alias App.Model.EquipmentBatchItem
  alias App.ViewModel.EquipmentItemFormViewModel

  # A draft in a batch (#1224), as a phone adds or changes it: Add item's fields and its
  # checks (EquipmentItemFormViewModel.validate_details/1), except that a category can
  # wait until before the send. `category` is "" for Choose later, "kind:<D4H id>", or
  # "new:<id>" for one the batch adds.
  @primary_key false
  embedded_schema do
    field :title, Field.TrimmedString
    field :category, :string, default: ""
    field :barcode, Field.TrimmedString
    field :serial, Field.TrimmedString
    field :quantity, :integer, default: 1
    field :brand, Field.TrimmedString
    field :model, Field.TrimmedString
    field :expires_on, :date
    field :notes, Field.TrimmedString
  end

  @fields [
    :title,
    :category,
    :barcode,
    :serial,
    :quantity,
    :brand,
    :model,
    :expires_on,
    :notes
  ]

  def from_draft(%EquipmentBatchItem{} = draft) do
    %__MODULE__{
      title: draft.title,
      category: category_value(draft),
      barcode: draft.barcode,
      serial: draft.serial,
      quantity: draft.quantity,
      brand: draft.brand,
      model: draft.model,
      expires_on: draft.expires_on,
      notes: draft.notes
    }
  end

  @doc """
  The form for another item like `draft`: its category, brand, and model, and its name
  counted on. Never its codes, quantity, expiry, notes, or photos.
  """
  def next(%EquipmentBatchItem{} = draft) do
    %__MODULE__{
      title: EquipmentItemFormViewModel.next_title(draft.title),
      category: category_value(draft),
      brand: draft.brand,
      model: draft.model
    }
  end

  def category_value(%{category_id: id}) when is_integer(id), do: "new:#{id}"
  def category_value(%{d4h_kind_id: id}) when is_integer(id), do: "kind:#{id}"
  def category_value(_draft), do: ""

  @doc """
  The form's changeset. `type` is the category's `item_type`, or nil for Choose later.
  More than 1 is one D4H record with a count, which only a supply has, and no code of its
  own. A blank quantity is an error, never a quiet 1.
  """
  def changeset(%__MODULE__{} = form, params, type \\ nil) do
    form
    |> cast(params, @fields, message: &cast_message/2)
    |> EquipmentItemFormViewModel.validate_details()
    |> EquipmentItemFormViewModel.validate_model_has_brand()
    |> validate_length(:notes, max: 2000)
    |> validate_quantity_entered(params)
    |> validate_number(:quantity,
      greater_than: 0,
      less_than: 1_000_000,
      message: "Enter a whole number, 1 or more."
    )
    |> validate_count(type)
  end

  # Cast gives a blank the field's default, 1.
  defp validate_quantity_entered(changeset, params) do
    if is_binary(params["quantity"]) and String.trim(params["quantity"]) == "",
      do: add_error(changeset, :quantity, "Enter a whole number, 1 or more."),
      else: changeset
  end

  defp cast_message(:quantity, _meta), do: "Enter a whole number, 1 or more."
  defp cast_message(:expires_on, _meta), do: "Enter a date."
  defp cast_message(_field, _meta), do: nil

  defp validate_count(changeset, type) do
    if get_field(changeset, :quantity) in [nil, 1] do
      changeset
    else
      changeset
      |> then(
        &if type in [nil, "supply"],
          do: &1,
          else: add_error(&1, :quantity, "Only a Supply category takes more than 1.")
      )
      |> no_code(:barcode, "Clear this. An item with a quantity above 1 has no barcode.")
      |> no_code(:serial, "Clear this. An item with a quantity above 1 has no serial number.")
    end
  end

  defp no_code(changeset, field, text),
    do: if(get_field(changeset, field), do: add_error(changeset, field, text), else: changeset)

  @doc """
  `params` typed over `opened`, once someone else has changed it to `saved`: fields only
  they changed take what they saved, and a field both changed keeps what's typed here.
  `{params, clashes}`, each clash `{field, value}` as they saved it, so neither change is
  lost without a word.
  """
  def merge(params, %__MODULE__{} = opened, %__MODULE__{} = saved) do
    opened = words(opened)
    saved = words(saved)
    changed = for {field, value} <- saved, value != opened[field], do: field
    mine = Enum.reject(changed, &(Map.get(params, &1, opened[&1]) == opened[&1]))

    {Map.merge(params, Map.take(saved, changed -- mine)), clashes(params, saved, mine)}
  end

  defp clashes(params, saved, mine),
    do: for(field <- Enum.sort(mine), params[field] != saved[field], do: {field, saved[field]})

  defp words(form),
    do:
      form
      |> Map.from_struct()
      |> Map.new(fn {field, value} -> {to_string(field), to_string(value)} end)
end
