defmodule App.ViewModel.MemberDetailsViewModel do
  use App, :view_model

  alias App.Adapter.D4H
  alias App.Field
  alias App.Model.Member
  alias App.Validate

  # A member's own address and emergency contacts (#156). Lengths are D4H's.
  @primary_key false
  embedded_schema do
    field :address, Field.TrimmedString
    field :contact1_name, Field.TrimmedString
    field :contact1_relation, Field.TrimmedString
    field :contact1_primary_phone, Field.TrimmedString
    field :contact1_secondary_phone, Field.TrimmedString
    field :contact2_name, Field.TrimmedString
    field :contact2_relation, Field.TrimmedString
    field :contact2_primary_phone, Field.TrimmedString
    field :contact2_secondary_phone, Field.TrimmedString
  end

  @fields [
    :address,
    :contact1_name,
    :contact1_relation,
    :contact1_primary_phone,
    :contact1_secondary_phone,
    :contact2_name,
    :contact2_relation,
    :contact2_primary_phone,
    :contact2_secondary_phone
  ]

  @contact1 [
    :contact1_name,
    :contact1_relation,
    :contact1_primary_phone,
    :contact1_secondary_phone
  ]
  @contact2 [
    :contact2_name,
    :contact2_relation,
    :contact2_primary_phone,
    :contact2_secondary_phone
  ]

  @phone_error "Enter a phone number with its area code, like 604-555-1234."

  @doc "The form for the member's copy."
  def from_member(%Member{} = member) do
    struct(
      __MODULE__,
      [address: member.address] ++
        contact(:contact1, member.primary_emergency_contact) ++
        contact(:contact2, member.secondary_emergency_contact)
    )
  end

  defp contact(prefix, contact) do
    for {key, value} <- contact || D4H.Member.empty_contact(),
        do: {String.to_existing_atom("#{prefix}_#{key}"), value}
  end

  @doc "The form's values in a change set row's shape: \"address\" and the two contacts."
  def to_values(%__MODULE__{} = form) do
    %{
      "address" => form.address,
      "primary_emergency_contact" => values(form, :contact1),
      "secondary_emergency_contact" => values(form, :contact2)
    }
  end

  defp values(form, prefix) do
    Map.new(D4H.Member.empty_contact(), fn {key, _nil} ->
      {key, Map.fetch!(form, String.to_existing_atom("#{prefix}_#{key}"))}
    end)
  end

  def changeset(%__MODULE__{} = form, params \\ %{}) do
    form
    |> cast(params, @fields)
    |> validate_length(:address, max: 300)
    |> validate_length(:contact1_name, max: 80)
    |> validate_length(:contact1_relation, max: 80)
    |> validate_length(:contact1_primary_phone, max: 100)
    |> validate_length(:contact1_secondary_phone, max: 100)
    |> validate_length(:contact2_name, max: 80)
    |> validate_length(:contact2_relation, max: 80)
    |> validate_length(:contact2_primary_phone, max: 100)
    |> validate_length(:contact2_secondary_phone, max: 100)
    |> Validate.in_field_order(@fields)
  end

  @doc """
  changeset/2 for the emergency contacts' page: one with anything filled in needs a name
  and a phone number. Change mailing address leaves this out, since it can't fix them.
  """
  def contacts_changeset(%__MODULE__{} = form, params \\ %{}) do
    form
    |> changeset(params)
    |> validate_contact(@contact1)
    |> validate_contact(@contact2)
    |> Validate.in_field_order(@fields)
  end

  defp validate_contact(changeset, [name, _relation, phone, other_phone] = fields) do
    if Enum.any?(fields, &(get_field(changeset, &1) not in [nil, ""])) do
      changeset
      |> validate_required([name], message: "Enter the contact's name.")
      |> validate_required([phone], message: @phone_error)
      |> validate_phone(phone)
      |> validate_phone(other_phone)
    else
      changeset
    end
  end

  # Not validate_change, which skips a number from D4H the member left as it was.
  defp validate_phone(changeset, field) do
    phone = get_field(changeset, field)

    if phone not in [nil, ""] and Service.Phone.normalize(phone) == nil,
      do: add_error(changeset, field, @phone_error),
      else: changeset
  end

  @doc """
  The names of the contacts `old` had and `new` leaves empty. One moved to the other
  place isn't removed, and one saved with no name has none to say.
  """
  def removed_contacts(%__MODULE__{} = old, %__MODULE__{} = new) do
    kept = [nil, "", new.contact1_name, new.contact2_name]

    for name <- [:contact1_name, :contact2_name],
        Map.fetch!(new, name) in [nil, ""],
        removed = Map.fetch!(old, name),
        removed not in kept,
        do: removed
  end

  # :insert, not :validate, so a failed save shows the error summary.
  def validate(form, params), do: form |> changeset(params) |> apply_action(:insert)

  def validate_contacts(form, params),
    do: form |> contacts_changeset(params) |> apply_action(:insert)
end
