defmodule App.Operation.RecordD4HChanges do
  import Ecto.Query

  alias App.Model.ChangeSetRow
  alias App.Model.CustomField
  alias App.Model.D4HChange
  alias App.Model.EquipmentItem
  alias App.Model.Group
  alias App.Model.Member
  alias App.Model.Qualification
  alias App.Model.Team
  alias App.Repo

  # Keeps what each D4H refresh and sync changed in the local copy as `d4h_changes`, the
  # history on member, activity, and equipment item pages (#174, step 3). The upsert
  # stages call record/4 and removed/3 as they write. They only record inside
  # recording/3, which the full refresh and the sync wrap around their run. It lives in
  # the process dictionary so the stages, shared by both runs and called from many
  # places, don't each pass it on. Writes run in the caller's process; only D4H fetches
  # run in tasks.

  @key {__MODULE__, :run}

  # Fields compared per kind. Anything else D4H sends, such as `updatedAt`, is noise.
  @tracked %{
    member: ~w(name position d4h_status d4h_permission joined_at left_at custom_values)a,
    activity: ~w(title started_at finished_at is_published tags custom_values deleted_at)a,
    attendance: ~w(status started_at finished_at duration_in_minutes)a,
    award: ~w(starts_at ends_at)a,
    group_membership: [],
    # Where it is is three ids, kept in words as `where` (#1014): see describe_where/4.
    equipment_item:
      ~w(title item_type kind status d4h_container_id member_id d4h_location_id barcode serial
         expires_at custom_values cost_per_km_cents cost_per_hour_cents cost_per_use_cents)a
  }

  # The change set actions that write each kind: a Records team's edits, and an item's
  # Change item and Change fields on any team.
  @edit_actions %{
    member: ~w(create_member update_member retire_member rejoin_member)a,
    activity: ~w(create_activity update_activity delete_activity)a,
    award: ~w(award_qualification remove_award)a,
    group_membership: ~w(add_group_member remove_group_member)a,
    equipment_item:
      ~w(create_equipment_item update_equipment_item delete_equipment_item retire_equipment_item
         return_equipment_item)a
  }

  # An item's place: inside another item, with a member, or at a D4H location.
  @place_fields ~w(d4h_container_id member_id d4h_location_id)

  # Named in `fields` when they change, but their values are never kept.
  @contact_fields ~w(email phone address primary_emergency_contact secondary_emergency_contact)a

  # Nil until the first sync copies them (#423, #681). That fill is the baseline, not a
  # change.
  @filled_later ~w(primary_emergency_contact secondary_emergency_contact custom_values)a

  @doc """
  Runs `fun` with recording on for `team`. A team's first full refresh records nothing:
  it copies the whole team, and that is the baseline, not a change.
  """
  def recording(%Team{} = team, now, fun) do
    if team.d4h_refreshed_at do
      Process.put(@key, %{
        team_id: team.id,
        seen_after: team.d4h_synced_at || team.d4h_refreshed_at,
        seen_at: now
      })
    end

    try do
      fun.()
    after
      Process.delete(@key)
    end
  end

  @doc """
  What changed between `old` and `new`, two versions of one record, either nil. Returns
  nil when nothing tracked changed, else the action, the changed fields, and the old and
  new values of those fields with string keys. Contact details appear in `fields` only.
  """
  def diff(_kind, nil, nil), do: nil

  def diff(kind, nil, new), do: whole(kind, :added, :new_value, new)
  def diff(kind, old, nil), do: whole(kind, :removed, :old_value, old)

  def diff(kind, old, new) do
    changed = for f <- tracked(kind), changed?(f, Map.get(old, f), Map.get(new, f)), do: f

    if changed == [] do
      nil
    else
      kept = changed -- @contact_fields

      %{
        action: :changed,
        fields: Enum.map(changed, &Atom.to_string/1),
        old_value: values(old, kept),
        new_value: values(new, kept)
      }
    end
  end

  # Custom field values (#681) are kept as text people read, by field title, and only
  # for the fields that changed, since their ids and option ids mean nothing later. A
  # member's keep the titles alone, never the values, as for contact details.
  defp describe_custom_values(kind, %{fields: fields} = change, old, new) do
    if "custom_values" in fields do
      old_values = old.custom_values || %{}
      new_values = new.custom_values || %{}
      keys = Enum.uniq(Map.keys(old_values) ++ Map.keys(new_values))
      ids = Enum.filter(keys, &(old_values[&1] != new_values[&1]))
      index = CustomField.index(new.team_id)
      put_custom_values(kind, change, index, {old_values, new_values}, ids, new.team_id)
    else
      change
    end
  end

  defp put_custom_values(:member, change, index, _values, ids, _team_id) do
    titles = ids |> Enum.map(&((index[&1] && index[&1].title) || "Field #{&1}")) |> Enum.sort()

    %{
      change
      | old_value: Map.delete(change.old_value, "custom_values"),
        new_value: Map.put(change.new_value, "custom_values", titles)
    }
  end

  defp put_custom_values(_kind, change, index, {old_values, new_values}, ids, team_id) do
    tz = team_id |> Team.get!() |> Map.fetch!(:timezone)

    %{
      change
      | old_value:
          Map.put(change.old_value, "custom_values", describe(index, old_values, ids, tz)),
        new_value:
          Map.put(change.new_value, "custom_values", describe(index, new_values, ids, tz))
    }
  end

  defp describe(index, values, ids, tz), do: CustomField.describe_values(index, values, ids, tz)

  # An item moved (#1014): its 3 place ids become one `where`, kept in words, since a
  # container or member can go before the page reads it. "Rescue 1", "Sam Rivera", "Yard".
  defp describe_where(%{action: :changed, fields: fields} = change, :equipment_item, old, new) do
    if Enum.any?(fields, &(&1 in @place_fields)) do
      %{
        change
        | fields:
            fields |> Enum.map(&if(&1 in @place_fields, do: "where", else: &1)) |> Enum.uniq(),
          old_value:
            change.old_value |> Map.drop(@place_fields) |> Map.put("where", place_words(old)),
          new_value:
            change.new_value |> Map.drop(@place_fields) |> Map.put("where", place_words(new))
      }
    else
      change
    end
  end

  defp describe_where(change, _kind, _old, _new), do: change

  defp place_words(%{d4h_container_id: id, team_id: team_id}) when is_integer(id) do
    EquipmentItem
    |> where([i], i.team_id == ^team_id and i.d4h_equipment_id == ^id)
    |> select([i], i.title)
    |> Repo.one() || "another item"
  end

  defp place_words(%{member_id: id, team_id: team_id}) when is_integer(id) do
    Member
    |> where([m], m.team_id == ^team_id and m.id == ^id)
    |> select([m], m.name)
    |> Repo.one() || "a member"
  end

  defp place_words(%{location_title: title}) when is_binary(title), do: title
  defp place_words(_item), do: "no location"

  defp changed?(field, nil, _new) when field in @filled_later, do: false
  defp changed?(_field, old, new), do: old != new

  # A record added or removed whole keeps its fields, not its custom field values.
  defp whole(kind, action, side, record) do
    values = values(record, Map.fetch!(@tracked, kind) -- [:custom_values])
    Map.put(%{action: action, fields: [], old_value: nil, new_value: nil}, side, values)
  end

  defp tracked(:member), do: @tracked.member ++ @contact_fields
  defp tracked(kind), do: Map.fetch!(@tracked, kind)

  defp values(record, fields) do
    Map.new(fields, fn f -> {Atom.to_string(f), json(Map.get(record, f))} end)
  end

  defp json(%DateTime{} = datetime), do: DateTime.to_iso8601(datetime)
  defp json(value), do: value

  @doc """
  Records the change from `old` to `new`, either nil, when recording is on. `kind` is
  one of `D4HChange`'s record kinds. Returns `new`.
  """
  def record(kind, old, new, opts \\ []) do
    with %{} = run <- Process.get(@key),
         %{} = change <- diff(kind, old, new),
         record = new || old,
         false <- own_write?(run, kind, change, record) do
      change = kind |> describe_custom_values(change, old, new) |> describe_where(kind, old, new)

      run
      |> build(kind, change, record, opts)
      |> D4HChange.insert!()
    end

    new
  end

  @doc "Records each of `records` as removed, when recording is on."
  def removed(kind, records, opts \\ []) do
    if Process.get(@key), do: Enum.each(records, &record(kind, &1, nil, opts))
    :ok
  end

  defp build(run, kind, change, record, opts) do
    %D4HChange{
      team_id: run.team_id,
      record_kind: kind,
      action: change.action,
      fields: change.fields,
      old_value: change.old_value,
      new_value: change.new_value,
      seen_after: run.seen_after,
      seen_at: run.seen_at,
      member_id: member_id(kind, record),
      activity_id: activity_id(kind, record),
      qualification_id: Map.get(record, :qualification_id),
      group_id: Map.get(record, :group_id),
      equipment_item_id: if(kind == :equipment_item, do: record.id),
      d4h_record_id: d4h_id(kind, record),
      label: opts[:label] || label(kind, record)
    }
  end

  defp member_id(:member, record), do: record.id
  defp member_id(:activity, _record), do: nil
  # The member who holds it: the item's history isn't theirs.
  defp member_id(:equipment_item, _record), do: nil
  defp member_id(_kind, record), do: record.member_id

  defp activity_id(:activity, record), do: record.id
  defp activity_id(:attendance, record), do: record.activity_id
  defp activity_id(_kind, _record), do: nil

  defp d4h_id(:member, r), do: r.d4h_member_id
  defp d4h_id(:activity, r), do: r.d4h_activity_id
  defp d4h_id(:attendance, r), do: r.d4h_attendance_id
  defp d4h_id(:award, r), do: r.d4h_award_id
  defp d4h_id(:group_membership, r), do: r.d4h_group_membership_id
  defp d4h_id(:equipment_item, r), do: r.d4h_equipment_id

  # Qualifications and groups can be deleted by a later refresh, so their name is kept.
  defp label(:award, %{qualification_id: id}) when is_integer(id),
    do: Qualification |> where(id: ^id) |> select([q], q.title) |> Repo.one()

  defp label(:group_membership, %{group_id: id}) when is_integer(id),
    do: Group |> where(id: ^id) |> select([g], g.title) |> Repo.one()

  defp label(_kind, _record), do: nil

  # SAR Duty's own writes reach the copy on the next sync, like anyone's. They're on the
  # page already from their change set, so a change that matches a row applied in the
  # last day isn't recorded twice, and nor is a row SAR Duty deleted (#704). Group rules
  # update the copy as they write, so their changes never show up here.
  defp own_write?(run, :attendance, %{action: action}, record)
       when action in [:added, :changed] do
    since = DateTime.add(run.seen_at, -1, :day)

    ChangeSetRow
    |> where([r], r.team_id == ^run.team_id and r.status == :applied)
    |> where([r], r.d4h_record_id == ^record.d4h_attendance_id and r.applied_at >= ^since)
    |> select([r], r.new_value)
    |> Repo.all()
    |> Enum.any?(&same_status?(&1["status"], record.status))
  end

  defp own_write?(run, :attendance, %{action: :removed}, record) do
    since = DateTime.add(run.seen_at, -1, :day)

    ChangeSetRow
    |> where([r], r.team_id == ^run.team_id and r.status == :applied)
    |> where([r], r.action == :delete_attendance)
    |> where([r], r.d4h_record_id == ^record.d4h_attendance_id and r.applied_at >= ^since)
    |> Repo.exists?()
  end

  # An edit, such as one of a team on SAR Duty Records (docs/records.md) or an item's
  # Change item, is on the page from its row, so the sync that copies it back doesn't
  # record it again as seen in D4H.
  defp own_write?(run, kind, _change, record) when is_map_key(@edit_actions, kind) do
    ChangeSetRow
    |> where([r], r.team_id == ^run.team_id and r.status == :applied)
    |> where([r], r.action in ^@edit_actions[kind] and r.d4h_record_id == ^d4h_id(kind, record))
    |> where([r], r.applied_at >= ^run.seen_after)
    |> Repo.exists?()
  end

  defp own_write?(_run, _kind, _change, _record), do: false

  # Change sets hold D4H's status, "ATTENDING"; the copy holds it lowercased.
  defp same_status?(a, b) when is_binary(a) and is_binary(b),
    do: String.downcase(a) == String.downcase(b)

  defp same_status?(_a, _b), do: false
end
