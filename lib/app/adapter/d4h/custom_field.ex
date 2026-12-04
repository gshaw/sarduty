defmodule App.Adapter.D4H.CustomField do
  alias App.Adapter.D4H.Parse

  # One of D4H's custom fields (#681): the team's own or its organisation's. Only the
  # targets SAR Duty copies are built; the rest come back nil. `d4h_bundle_id` is its
  # resource bundle's (#872), or nil when it's in none.
  defstruct d4h_custom_field_id: nil,
            target: nil,
            title: nil,
            field_type: nil,
            required: false,
            restricted: false,
            member_privacy: nil,
            hint: nil,
            value_units: nil,
            ordering: 0,
            owner_type: nil,
            owner_id: nil,
            archived_at: nil,
            options: [],
            d4h_bundle_id: nil,
            d4h_created_at: nil,
            searchable: false,
            frozen: false

  @targets %{
    "Event" => "event",
    "Exercise" => "exercise",
    "Incident" => "incident",
    "Member" => "member",
    "Equipment" => "equipment",
    # Fields on the team itself, such as BCSARA's Duty Phone (#1056 step 5).
    "Team" => "team",
    # Safety reports' fields (#841). App.Model.CustomField leaves this target out of its
    # own list, so they're copied but never on the Fields pages.
    "HealthSafetyReport" => "safety_report"
  }

  def targets, do: Map.values(@targets)

  @doc "SAR Duty's name for one of D4H's targets, or nil for one it doesn't copy."
  def target(d4h_target), do: @targets[d4h_target]

  @doc ~s(D4H's name for one of SAR Duty's targets: "incident" is "Incident".)
  def d4h_target(target) do
    {d4h_target, ^target} = Enum.find(@targets, &(elem(&1, 1) == target))
    d4h_target
  end

  def build(record) do
    case @targets[record["targetResourceType"]] do
      nil -> nil
      target -> build(record, target)
    end
  end

  defp build(record, target) do
    owner = owner(record)

    struct!(details(record), %{
      d4h_custom_field_id: record["id"],
      target: target,
      title: record["title"],
      field_type: downcase(record["type"] || "TEXT"),
      required: record["mandatory"] == true,
      restricted: record["restricted"] == "RESTRICTED",
      member_privacy: downcase(record["memberPrivacy"]),
      hint: blank_to_nil(record["hint"]),
      value_units: blank_to_nil(record["valueUnits"]),
      ordering: record["ordering"] || 0,
      owner_type: owner["resourceType"],
      owner_id: owner["id"],
      archived_at: Parse.optional_datetime(record["archivedAt"]),
      options: Enum.map(record["options"] || [], &option/1)
    })
  end

  # What SAR Duty copies for the Fields pages and #724 (#872): its bundle, when it was
  # added, and D4H's own flags.
  defp details(record) do
    bundle = if is_map(record["bundle"]), do: record["bundle"], else: %{}

    %__MODULE__{
      d4h_bundle_id: bundle["id"],
      d4h_created_at: Parse.optional_datetime(record["createdAt"]),
      searchable: record["searchable"] == true,
      frozen: record["frozen"] == true
    }
  end

  @doc """
  One choice, as `CustomField.options` keeps it. Its owner is who added it: a team can
  add choices to its organisation's field (#872).
  """
  def option(record) do
    owner = owner(record)

    %{
      "id" => record["id"],
      "label" => record["label"],
      "ordering" => record["ordering"] || 0,
      "archived" => record["archivedAt"] != nil,
      "owner_type" => owner["resourceType"],
      "owner_id" => owner["id"]
    }
  end

  defp owner(record), do: if(is_map(record["owner"]), do: record["owner"], else: %{})

  defp downcase(nil), do: nil
  defp downcase(value), do: String.downcase(value)

  defp blank_to_nil(value) when value in [nil, ""], do: nil
  defp blank_to_nil(value), do: value
end
