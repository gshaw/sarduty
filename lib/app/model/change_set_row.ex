defmodule App.Model.ChangeSetRow do
  use App, :model

  alias App.Model.ChangeSet
  alias App.Model.ChangeSetRow
  alias App.Model.Member
  alias App.Model.Team
  alias App.Repo

  # One D4H record in a change set. `old_value` is what D4H had when the row was proposed
  # and `new_value` what it gets, both with string keys. `d4h_record_id` is the attendance
  # row or group membership; a create fills it from D4H's answer. A row stays proposed
  # until it's applied, fails with D4H's error, or is skipped because D4H changed first.
  # A row on an activity the same set creates (#341) has `"created_in_set" => true` in
  # `new_value` and no activity id until the create applies. So does a certificate's
  # row on the award its set makes (#493), with no award id until the award applies, and
  # a custom field's row in the bundle its set adds (#1056), and a safety report's photo
  # and approval on the report its set writes (#841).
  schema "change_set_rows" do
    belongs_to :change_set, ChangeSet
    belongs_to :team, Team
    belongs_to :member, Member

    field :action, Ecto.Enum,
      values: [
        :update_attendance,
        :create_attendance,
        :delete_attendance,
        :add_group_member,
        :remove_group_member,
        :create_member,
        :update_member,
        :retire_member,
        :rejoin_member,
        :set_member_photo,
        :remove_member_photo,
        :set_team_logo,
        :remove_team_logo,
        :create_activity,
        :update_activity,
        :delete_activity,
        :publish_activity,
        :create_qualification,
        :update_qualification,
        :delete_qualification,
        :award_qualification,
        :attach_award_document,
        :remove_award,
        :create_group,
        :update_group,
        :delete_group,
        :create_equipment_usage,
        :update_equipment_usage,
        :delete_equipment_usage,
        :set_activity_tags,
        :create_equipment_item,
        :update_equipment_item,
        :delete_equipment_item,
        :retire_equipment_item,
        :return_equipment_item,
        :attach_equipment_photo,
        :rename_equipment_brand,
        :merge_equipment_brand,
        :delete_equipment_brand,
        :rename_equipment_model,
        :merge_equipment_model,
        :delete_equipment_model,
        :rename_equipment_place,
        :delete_equipment_place,
        :create_equipment_place,
        :create_equipment_group,
        :create_equipment_kind,
        :rename_equipment_kind,
        :delete_equipment_kind,
        :create_whiteboard_note,
        :update_whiteboard_note,
        :delete_whiteboard_note,
        :create_location_bookmark,
        :update_location_bookmark,
        :delete_location_bookmark,
        :create_custom_field,
        :update_custom_field,
        :delete_custom_field,
        :create_custom_field_option,
        :update_custom_field_option,
        :create_resource_bundle,
        :update_team,
        :create_safety_report,
        :update_safety_report,
        :attach_safety_report_document,
        :approve_safety_report,
        :unapprove_safety_report
      ]

    field :d4h_record_id, :integer
    field :old_value, :map, redact: true
    field :new_value, :map, redact: true
    field :reason, :string, redact: true
    field :status, Ecto.Enum, values: [:proposed, :applied, :failed, :skipped]
    field :error, :string
    field :applied_at, :utc_datetime_usec
    # What D4H answered an applied write with, built by the adapter, for a caller that
    # updates its copy from it (#1056). On a failed one, the %D4H.Error{}, whose status
    # says whether D4H refused it or may have it (#1224). Never stored.
    field :answer, :any, virtual: true
    timestamps(type: :utc_datetime_usec)
  end

  @doc "Records how the write went: `{:applied, d4h_record_id}`, or `{status, error}`."
  def record!(%ChangeSetRow{} = row, {:applied, d4h_record_id}, now),
    do: row |> applied(d4h_record_id, now) |> Repo.update!()

  def record!(%ChangeSetRow{} = row, {:applied, d4h_record_id, answer}, now) do
    recorded =
      row
      |> applied(d4h_record_id, now)
      |> change(new_value: answered_value(row, answer))
      |> Repo.update!()

    %{recorded | answer: answer}
  end

  def record!(%ChangeSetRow{} = row, {status, error}, _now) when status in [:failed, :skipped] do
    row |> change(status: status, error: error) |> Repo.update!()
  end

  # Records finds a brand or model ignoring case (#1142), so History shows the names it
  # kept, "Motorola" for "motorola" typed.
  defp answered_value(%ChangeSetRow{action: action} = row, %{brand: _, model: _} = answer)
       when action in [:create_equipment_item, :update_equipment_item] do
    answered = %{"brand" => answer.brand, "model" => answer.model}
    Map.merge(row.new_value, Map.take(answered, Map.keys(row.new_value)))
  end

  # The document D4H made of a batch's photo (#1224), beside the item it's on.
  defp answered_value(%ChangeSetRow{action: :attach_equipment_photo} = row, answer),
    do: Map.put(row.new_value, "d4h_document_id", answer.d4h_document_id)

  defp answered_value(row, _answer), do: row.new_value

  defp applied(row, d4h_record_id, now),
    do: change(row, status: :applied, d4h_record_id: d4h_record_id, error: nil, applied_at: now)

  @doc "Fills in the activity a `created_in_set` row goes on, once the set has created it."
  def fill_activity!(%ChangeSetRow{} = row, d4h_activity_id) do
    new_value = Map.put(row.new_value, "d4h_activity_id", d4h_activity_id)

    record_id =
      if row.action in [:publish_activity, :update_activity, :set_activity_tags],
        do: d4h_activity_id,
        else: row.d4h_record_id

    row |> change(new_value: new_value, d4h_record_id: record_id) |> Repo.update!()
  end

  @doc "Fills in the award a `created_in_set` certificate row goes on (#493)."
  def fill_award!(%ChangeSetRow{} = row, d4h_award_id) do
    new_value = Map.put(row.new_value, "d4h_award_id", d4h_award_id)
    row |> change(new_value: new_value) |> Repo.update!()
  end

  @doc "Fills in the report a `created_in_set` safety report row goes on (#841)."
  def fill_safety_report!(%ChangeSetRow{} = row, d4h_safety_report_id) do
    new_value = Map.put(row.new_value, "d4h_safety_report_id", d4h_safety_report_id)

    row
    |> change(new_value: new_value, d4h_record_id: d4h_safety_report_id)
    |> Repo.update!()
  end

  @doc "Fills in the bundle a `created_in_set` field row goes in (#1056)."
  def fill_bundle!(%ChangeSetRow{} = row, d4h_bundle_id) do
    new_value = Map.put(row.new_value, "d4h_bundle_id", d4h_bundle_id)
    row |> change(new_value: new_value) |> Repo.update!()
  end

  @doc "Whether the row goes on an activity, an award, or a bundle the same set creates."
  def created_in_set?(%ChangeSetRow{new_value: %{"created_in_set" => true}}), do: true
  def created_in_set?(%ChangeSetRow{}), do: false
end
