defmodule App.ViewModel.EquipmentItemFormViewModel do
  use App, :view_model

  alias App.Field
  alias App.Model.EquipmentItem
  alias Service.NameSort

  @types [{"Equipment", "equipment"}, {"Vehicle", "vehicle"}, {"Supply", "supply"}]

  # Adding or changing an equipment item (#271, #1149). `place` is where it is, as a value
  # from places/3: "Team", "EquipmentLocation:<id>", "Equipment:<id>", "Member:<id>", or
  # "new" for `new_place`, a location by title. `d4h_kind_id` is the item's category: a
  # D4H team adds an item with one, and D4H sets its type from it; a Records team sets it
  # on Add item and Change item. `adding` is set, never cast, for a new item.
  @primary_key false
  embedded_schema do
    field :title, Field.TrimmedString
    field :item_type, :string, default: "equipment"
    field :brand, Field.TrimmedString
    field :model, Field.TrimmedString
    field :status, :string, default: "operational"
    field :place, :string, default: "Team"
    field :new_place, Field.TrimmedString
    field :barcode, Field.TrimmedString
    field :serial, Field.TrimmedString
    field :expires_on, :date
    field :notes, :string
    field :d4h_kind_id, :integer
    field :adding, :boolean, default: false
  end

  @fields [
    :title,
    :item_type,
    :brand,
    :model,
    :status,
    :place,
    :new_place,
    :barcode,
    :serial,
    :expires_on,
    :notes,
    :d4h_kind_id
  ]

  # The statuses a form sets, on both kinds of team (#1149). Retire item retires, and
  # Return to service undoes it, since a status leaves D4H's retired date and reason
  # behind. D4H's Inactive and Wishlist are in no form.
  @form_statuses ~w(operational unserviceable lost)

  def types, do: @types

  @doc "The statuses Change item and Add item offer: In service, Unserviceable, and Lost."
  def statuses, do: Enum.filter(EquipmentItem.statuses(), &(elem(&1, 1) in @form_statuses))

  @doc """
  Whether a save may change `item`'s status: never a retired one's, nor one D4H marks
  Inactive or Wishlist.
  """
  def status_changes?(nil), do: true
  def status_changes?(%EquipmentItem{status: status}), do: status in @form_statuses

  @doc "The form for an item, in the team's time zone, or an empty one."
  def from_item(nil, _timezone), do: %__MODULE__{adding: true}

  def from_item(%EquipmentItem{} = item, timezone) do
    %__MODULE__{
      title: item.title,
      item_type: item.item_type,
      brand: item.brand,
      model: item.model,
      status: if(status_changes?(item), do: item.status, else: "operational"),
      place: place(item),
      barcode: item.barcode,
      serial: item.serial,
      expires_on:
        item.expires_at && item.expires_at |> Service.Convert.utc_to_local(timezone) |> elem(0),
      notes: line_breaks(item.notes),
      d4h_kind_id: item.d4h_kind_id
    }
  end

  # A new place carries as its name: the next save finds the place the first one added
  # by name, rather than adding a second.
  def next(%__MODULE__{} = values) do
    %__MODULE__{
      values
      | title: next_title(values.title),
        new_place: if(values.place == "new", do: values.new_place),
        barcode: nil,
        serial: nil,
        notes: nil,
        adding: true
    }
  end

  # Leading zeros keep their width, so "Helmet 09" is followed by "Helmet 10".
  def next_title(title) when is_binary(title) do
    case Regex.run(~r/\A(.*?)(\d+)\z/s, title) do
      [_whole, start, digits] ->
        number = Integer.to_string(String.to_integer(digits) + 1)
        start <> String.pad_leading(number, String.length(digits), "0")

      nil ->
        title
    end
  end

  def next_title(title), do: title

  @doc "Where an item is, as a `place` value. Its member must be preloaded."
  def place(%EquipmentItem{d4h_container_id: id}) when is_integer(id), do: "Equipment:#{id}"
  def place(%EquipmentItem{member: %{d4h_member_id: id}}), do: "Member:#{id}"

  def place(%EquipmentItem{d4h_location_id: id}) when is_integer(id),
    do: "EquipmentLocation:#{id}"

  def place(%EquipmentItem{}), do: "Team"

  @doc """
  The place select's options, grouped: no location, which D4H stores as with the team, the
  team's places, the items `item` could go inside, and its members, then a new place.
  """
  def places(items, members, item) do
    groups =
      Enum.reject(
        [
          {"Places", locations(items)},
          {"Inside an item", containers(items, item)},
          {"With a member", Enum.map(members, &{&1.name, "Member:#{&1.d4h_member_id}"})}
        ],
        &(elem(&1, 1) == [])
      )

    [{"No location", "Team"} | groups] ++ [{"A new place…", "new"}]
  end

  @doc """
  The brands on the team's items, most used first, for Brand's suggestions. Spellings
  that differ only in case count as one, so the list never offers both.
  """
  def brands(items), do: most_used(items, & &1.brand)

  @doc """
  The models on the team's items, most used first, for Model's suggestions: those of
  `brand` once one is typed, otherwise every model.
  """
  def models(items, brand) do
    items
    |> Enum.filter(&(blank?(brand) or EquipmentItem.same_name?(&1.brand, String.trim(brand))))
    |> most_used(& &1.model)
  end

  defp most_used(items, name) do
    items
    |> Enum.map(name)
    |> Enum.reject(&blank?/1)
    |> Enum.group_by(&String.downcase/1)
    |> Enum.map(fn {_key, [first | _] = names} -> {-length(names), first} end)
    |> Enum.sort()
    |> Enum.map(&elem(&1, 1))
  end

  defp blank?(text), do: not is_binary(text) or String.trim(text) == ""

  defp locations(items) do
    items
    |> Enum.filter(& &1.d4h_location_id)
    |> Enum.uniq_by(& &1.d4h_location_id)
    |> Enum.map(&{&1.location_title || "Location #{&1.d4h_location_id}", &1.d4h_location_id})
    |> Enum.sort_by(fn {title, id} -> {NameSort.key(title), id} end)
    |> Enum.map(fn {title, id} -> {title, "EquipmentLocation:#{id}"} end)
  end

  defp containers(items, item) do
    items
    |> Enum.reject(&(item && inside?(&1, item, items)))
    |> Enum.map(&container_option/1)
  end

  defp container_option(%EquipmentItem{kind: kind} = item) when is_binary(kind) and kind != "",
    do: [key: item.title, value: "Equipment:#{item.d4h_equipment_id}", "data-hint": kind]

  defp container_option(item), do: {item.title, "Equipment:#{item.d4h_equipment_id}"}

  # Whether `candidate` is `item` or sits inside it, at any depth.
  defp inside?(candidate, item, items) do
    by_id = Map.new(items, &{&1.d4h_equipment_id, &1})

    candidate
    |> Stream.iterate(&(&1 && by_id[&1.d4h_container_id]))
    |> Stream.take_while(& &1)
    |> Enum.take(50)
    |> Enum.any?(&(&1.d4h_equipment_id == item.d4h_equipment_id))
  end

  def changeset(%__MODULE__{} = form, params \\ %{}, service \\ :records) do
    form
    |> cast(params, @fields)
    |> validate_details()
    |> validate_inclusion(:item_type, Enum.map(@types, &elem(&1, 1)))
    |> validate_inclusion(:status, @form_statuses, message: "Choose a status from the list.")
    |> validate_model_brand(service)
    |> validate_format(:place, ~r/^(Team|new|(EquipmentLocation|Equipment|Member):\d+)$/)
    |> validate_new_place()
    |> validate_notes_and_category(service)
  end

  @doc "What every form for an item checks of its name, brand, model, and codes: a batch's too (#1224)."
  def validate_details(changeset) do
    changeset
    |> validate_required([:title], message: "Enter a name.")
    |> validate_length(:title, max: 100)
    |> validate_length(:brand, max: 80)
    |> validate_length(:model, max: 80)
    |> validate_length(:barcode, max: 80)
    |> validate_length(:serial, max: 100)
  end

  @doc "The error on an item D4H adds with a model and no brand, which it finds the model under."
  def validate_model_has_brand(changeset) do
    if get_field(changeset, :model) && !get_field(changeset, :brand),
      do: add_error(changeset, :brand, "Enter the model's brand."),
      else: changeset
  end

  defp validate_notes_and_category(changeset, service) do
    changeset
    |> untouched_notes()
    |> validate_category(service)
  end

  # A browser sends a text box's line breaks as \r\n, so both sides take \n, and an
  # untouched note is no change, even one of only spaces, which cast makes nil. Spaces
  # count: only a changed box of nothing but spaces is blank.
  defp untouched_notes(changeset) do
    notes = changeset.params["notes"]

    if is_binary(notes) and line_breaks(notes) == changeset.data.notes,
      do: delete_change(changeset, :notes),
      else: update_change(changeset, :notes, &blank_notes/1)
  end

  defp blank_notes(nil), do: nil

  defp blank_notes(notes) do
    notes = line_breaks(notes)
    if String.trim(notes) == "", do: nil, else: notes
  end

  defp line_breaks(nil), do: nil
  defp line_breaks(text), do: String.replace(text, ~r/\r\n?/, "\n")

  # D4H needs a category on every item it adds, and Records follows it on every add and
  # change (#1149). A D4H team's Change item has no Category: D4H's change takes none.
  defp validate_category(changeset, service) do
    if service == :records or get_field(changeset, :adding),
      do: validate_required(changeset, [:d4h_kind_id], message: "Choose a category."),
      else: changeset
  end

  defp validate_new_place(changeset) do
    if get_field(changeset, :place) == "new",
      do:
        changeset
        |> validate_required([:new_place], message: "Enter the new place.")
        |> validate_length(:new_place, max: 100),
      else: changeset
  end

  # D4H can hold a model with no brand, so a D4H team's Change item, which changes
  # neither, isn't checked. Its Add item finds the model under the brand, as Records does.
  defp validate_model_brand(changeset, service) do
    if service == :records or get_field(changeset, :adding),
      do: validate_model_has_brand(changeset),
      else: changeset
  end

  def validate(form, params, service \\ :records),
    do: form |> changeset(params, service) |> apply_action(:insert)
end
