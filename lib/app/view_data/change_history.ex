defmodule App.ViewData.ChangeHistory do
  import Ecto.Query

  alias App.Model.ChangeSetRow
  alias App.Model.CustomField
  alias App.Model.D4HChange
  alias App.Model.EquipmentItem
  alias App.Model.Member
  alias App.Model.MemberStandingChange
  alias App.Model.PublishedPDF
  alias App.Model.Team
  alias App.Repo
  alias App.ViewModel.ActivityFormViewModel

  # A member's, an activity's, or an equipment item's history (#174, step 3, and #1014):
  # what SAR Duty changed in D4H, from applied change set rows, and what the sync saw
  # change in D4H, from `d4h_changes`. A member's history adds the standing changes team
  # admins made (#366), `by: :team_admin`, and the sync's, `by: :sar_duty` with no
  # `source` (#1189); a member's and an activity's add the PDFs
  # published and withdrawn for them, such as a member's tax credit letters and an
  # activity's forms (#970). Each entry is a map: `at`, `by`
  # (`:sar_duty` or `:d4h`), `seen_after` for a D4H change (the last refresh before it),
  # `text`, and for SAR Duty's changes `source`, `applied_by`, and `reason`. Newest first.

  @limit 200

  def for_member(%Team{} = team, %Member{team_id: team_id} = member)
      when team_id == team.id do
    changes = D4HChange.for_member(team.id, member.id, @limit)

    rows =
      ChangeSetRow
      |> where([r], r.team_id == ^team.id and r.member_id == ^member.id)
      |> applied_rows()

    standing =
      team.id
      |> MemberStandingChange.for_member(member.id, @limit)
      |> Enum.map(&standing_entry/1)

    published =
      team.id
      |> PublishedPDF.get_all_for_member(member.id)
      |> Enum.flat_map(&published_entries/1)

    changes
    |> merge(rows, :member, team.timezone)
    |> Enum.concat(standing)
    |> Enum.concat(published)
    |> Enum.sort_by(& &1.at, {:desc, DateTime})
    |> Enum.take(@limit)
  end

  def for_activity(%Team{} = team, %{team_id: team_id} = activity)
      when team_id == team.id do
    changes = D4HChange.for_activity(team.id, activity.id, @limit)

    rows =
      ChangeSetRow
      |> join(:inner, [r], s in assoc(r, :change_set))
      |> where([r, s], r.team_id == ^team.id and s.activity_id == ^activity.id)
      |> applied_rows()

    published =
      team.id
      |> PublishedPDF.get_all_for_activity(activity.id)
      |> Enum.flat_map(&published_entries/1)

    changes
    |> merge(rows, :activity, team.timezone)
    |> Enum.concat(published)
    |> Enum.sort_by(& &1.at, {:desc, DateTime})
    |> Enum.take(@limit)
  end

  @item_row_actions [
    :create_equipment_item,
    :update_equipment_item,
    :retire_equipment_item,
    :return_equipment_item,
    :attach_equipment_photo
  ]

  @doc """
  An equipment item's history (#1014): SAR Duty's adds and changes, from its change set
  rows, and what the refresh saw change in D4H. Its use on activities is its Activities
  tab, so it stays out.
  """
  def for_equipment_item(%Team{} = team, %EquipmentItem{team_id: team_id} = item)
      when team_id == team.id do
    changes = D4HChange.for_equipment_item(team.id, item.id, @limit)
    index = CustomField.index(team.id)

    # Keyed by the item's D4H id: change_set_rows has no item column.
    rows =
      ChangeSetRow
      |> where([r], r.team_id == ^team.id and r.d4h_record_id == ^item.d4h_equipment_id)
      |> where([r], r.action in @item_row_actions)
      |> applied_rows()
      |> Enum.map(&item_row_words(&1, index, team))

    merge(changes, rows, :equipment_item, team.timezone)
  end

  @doc """
  The newest change to the item's status (#407 R33), from the same two sources as
  for_equipment_item/2, as data: `{:row, change_set_row_id}` for SAR Duty's, `:d4h` for
  one the refresh saw, or nil.
  """
  def last_status_change(%Team{} = team, %EquipmentItem{team_id: team_id} = item)
      when team_id == team.id do
    row =
      ChangeSetRow
      |> where([r], r.team_id == ^team.id and r.d4h_record_id == ^item.d4h_equipment_id)
      |> where([r], r.action in @item_row_actions and r.status == :applied)
      |> order_by([r], desc_nulls_last: r.applied_at, desc: r.id)
      |> Repo.all()
      |> Enum.find(&status_row?/1)

    change =
      team.id
      |> D4HChange.for_equipment_item(item.id, @limit)
      |> Enum.find(&("status" in &1.fields))

    cond do
      row && (change == nil or DateTime.after?(row.applied_at, change.seen_at)) -> {:row, row.id}
      change -> :d4h
      true -> nil
    end
  end

  defp status_row?(%ChangeSetRow{action: action})
       when action in [:retire_equipment_item, :return_equipment_item],
       do: true

  defp status_row?(%ChangeSetRow{new_value: new_value}), do: Map.has_key?(new_value, "status")

  # A row's custom field values and place in words, as the refresh keeps them, so one
  # set of sentences says both.
  defp item_row_words(%ChangeSetRow{} = row, index, team) do
    %{
      row
      | old_value: item_values_words(row.old_value || %{}, row.new_value, index, team),
        new_value: item_values_words(row.new_value, row.new_value, index, team)
    }
  end

  defp item_values_words(values, new, index, team) do
    values = if Map.has_key?(new, "place"), do: place_to_where(values, team), else: values

    case new["custom_values"] do
      %{} = changed ->
        ids = Map.keys(changed)
        custom = values["custom_values"] || %{}

        Map.put(
          values,
          "custom_values",
          CustomField.describe_values(index, custom, ids, team.timezone)
        )

      _none ->
        values
    end
  end

  defp place_to_where(values, team),
    do: values |> Map.delete("place") |> Map.put("where", place_words(team, values["place"]))

  # A Change item place (EquipmentItemFormViewModel), named as the item page's Where.
  defp place_words(team, %{"type" => "Equipment", "id" => id}) do
    EquipmentItem
    |> where([i], i.team_id == ^team.id and i.d4h_equipment_id == ^id)
    |> select([i], i.title)
    |> Repo.one() || "another item"
  end

  defp place_words(team, %{"type" => "Member", "id" => id}) do
    Member
    |> where([m], m.team_id == ^team.id and m.d4h_member_id == ^id)
    |> select([m], m.name)
    |> Repo.one() || "a member"
  end

  defp place_words(team, %{"type" => "EquipmentLocation", "id" => id}) do
    EquipmentItem
    |> where([i], i.team_id == ^team.id and i.d4h_location_id == ^id)
    |> where([i], not is_nil(i.location_title))
    |> select([i], i.location_title)
    |> limit(1)
    |> Repo.one() || "a place"
  end

  defp place_words(_team, %{"title" => title}), do: title
  defp place_words(_team, _team_or_none), do: "no location"

  # Publishing, and withdrawing when it was. Publishing again replaces with no line of
  # its own: the new one's "Published" says it.
  defp published_entries(%PublishedPDF{} = pdf) do
    published = %{
      id: "published-#{pdf.id}",
      at: pdf.inserted_at,
      seen_after: nil,
      by: :team_admin,
      kind: :published,
      applied_by: pdf.user && pdf.user.email,
      text: "Published #{pdf.name}, #{PublishedPDF.format_code(pdf.code)}"
    }

    withdrawn =
      if pdf.withdrawn_at,
        do: [
          %{
            published
            | id: "withdrawn-#{pdf.id}",
              at: pdf.withdrawn_at,
              applied_by: pdf.withdrawn_by && pdf.withdrawn_by.email,
              text: "Withdrew #{pdf.name}, #{PublishedPDF.format_code(pdf.code)}"
          }
        ],
        else: []

    [published | withdrawn]
  end

  defp applied_rows(query) do
    query
    |> where([r], r.status == :applied)
    |> order_by([r], desc_nulls_last: r.applied_at, desc: r.id)
    |> limit(@limit)
    |> preload([:member, change_set: [:activity, :group, :applied_by_user]])
    |> Repo.all()
  end

  defp merge(changes, rows, page, tz) do
    (Enum.map(changes, &d4h_entry(&1, page, tz)) ++
       Enum.map(rows, &sar_duty_entry(&1, page, tz)))
    |> Enum.sort_by(& &1.at, {:desc, DateTime})
    |> Enum.take(@limit)
  end

  defp d4h_entry(%D4HChange{} = change, page, tz) do
    %{
      id: "d4h-#{change.id}",
      at: change.seen_at,
      seen_after: change.seen_after,
      by: :d4h,
      kind: change.record_kind,
      text: describe(change, page, tz)
    }
  end

  defp sar_duty_entry(%ChangeSetRow{} = row, page, tz) do
    %{
      id: "row-#{row.id}",
      at: row.applied_at,
      seen_after: nil,
      by: :sar_duty,
      kind: row_kind(row.action),
      source: row.change_set.source,
      applied_by: row.change_set.applied_by_user && row.change_set.applied_by_user.email,
      reason: row.reason,
      text: describe_row(row, page, tz)
    }
  end

  # A change a team admin made to the member's standing in SAR Duty (#366).
  defp standing_entry(%MemberStandingChange{} = change) do
    %{
      id: "standing-#{change.id}",
      at: change.inserted_at,
      seen_after: nil,
      by: if(change.user_id, do: :team_admin, else: :sar_duty),
      kind: :standing,
      source: nil,
      applied_by: change.user && change.user.email,
      text: describe_standing(change)
    }
  end

  @doc "One change to a member's standing, as a sentence."
  def describe_standing(%MemberStandingChange{action: :away_added, details: d}),
    do: "Away period added: #{away_period(d)}"

  def describe_standing(%MemberStandingChange{action: :away_ended, details: d}),
    do: "Away period ended early: #{away_period(d)}"

  def describe_standing(%MemberStandingChange{action: :away_deleted, details: d}),
    do: "Away period deleted: #{away_period(d)}"

  def describe_standing(%MemberStandingChange{action: :not_a_person}), do: "Marked not a person"
  def describe_standing(%MemberStandingChange{action: :person}), do: "Marked as a person"
  def describe_standing(%MemberStandingChange{action: :card_cancelled}), do: "ID card cancelled"

  defp away_period(details) do
    days =
      Enum.map(
        ~w(starts_on ends_on),
        &(details[&1] |> Date.from_iso8601!() |> Service.Format.date_short())
      )

    "#{details["reason"]}, #{Enum.join(days, " to ")}"
  end

  @doc """
  One D4H change as a sentence, with times in time zone `tz`. `page` is `:member`,
  `:activity`, or `:equipment_item`, the page it shows on, which decides whether
  attendance names the activity or the member. The change's `activity` or `member` must
  be preloaded for attendance.
  """
  def describe(%D4HChange{record_kind: :member, action: :added}, _page, _tz),
    do: "Added to the team"

  def describe(%D4HChange{record_kind: :member, action: :changed} = c, _page, tz),
    do: c.fields |> Enum.map(&member_field(&1, c, tz)) |> Enum.uniq() |> sentences()

  def describe(%D4HChange{record_kind: :activity, action: :added}, _page, _tz),
    do: "Activity added"

  def describe(%D4HChange{record_kind: :activity, action: :changed} = c, _page, tz),
    do: c.fields |> Enum.map(&activity_field(&1, c, tz)) |> sentences()

  # On the member's page, a row removed in D4H reads as one removed in SAR Duty (#704),
  # not as if the activity went.
  def describe(
        %D4HChange{record_kind: :attendance, action: :removed, activity: %{title: title}},
        :member,
        _tz
      ),
      do: "Removed from #{title}"

  def describe(%D4HChange{record_kind: :attendance} = c, page, _tz) do
    who = attendance_subject(c, page)

    case c.action do
      :added -> "#{who} added to attendance as #{status(c.new_value["status"])}"
      :removed -> "#{who} removed from attendance"
      :changed -> "#{who} attendance changed: " <> attendance_changes(c)
    end
  end

  def describe(%D4HChange{record_kind: :award, action: :added} = c, _page, tz),
    do: "#{qualification(c)} awarded. #{expiry(c.new_value["ends_at"], tz)}"

  def describe(%D4HChange{record_kind: :award, action: :removed} = c, _page, _tz),
    do: "#{qualification(c)} removed"

  def describe(%D4HChange{record_kind: :award, action: :changed} = c, _page, tz) do
    if "ends_at" in c.fields,
      do: "#{qualification(c)} expiry changed. #{expiry(c.new_value["ends_at"], tz)}",
      else: "#{qualification(c)} start date changed to #{day(c.new_value["starts_at"], tz)}"
  end

  def describe(%D4HChange{record_kind: :group_membership, action: :added} = c, _page, _tz),
    do: "Added to the #{group(c)} group"

  def describe(%D4HChange{record_kind: :group_membership, action: :removed} = c, _page, _tz),
    do: "Removed from the #{group(c)} group"

  def describe(%D4HChange{record_kind: :equipment_item, action: :added}, _page, _tz),
    do: "Item added"

  def describe(%D4HChange{record_kind: :equipment_item, action: :changed} = c, _page, tz),
    do: c |> item_lines(c.fields, tz) |> sentences()

  # An item's fields in the item page's order, each with its row keys and D4H change
  # fields, which are the same names.
  @item_fields ~w(title item_type kind brand model status where barcode serial notes expires_at custom_values
                  cost_per_km_cents cost_per_hour_cents cost_per_use_cents)

  # A sentence for each of `fields` that changed, in the page's order.
  defp item_lines(%{old_value: old, new_value: new}, fields, tz) do
    old = old || %{}

    @item_fields
    |> Enum.filter(&(&1 in fields))
    |> Enum.flat_map(&item_line(&1, old[&1], new[&1], tz))
  end

  defp item_line("title", old, new, _tz), do: ["Name changed from #{blank(old)} to #{blank(new)}"]

  defp item_line("item_type", old, new, _tz),
    do: ["Type changed from #{blank(old)} to #{blank(new)}"]

  defp item_line("kind", old, new, _tz),
    do: ["Category changed from #{blank(old)} to #{blank(new)}"]

  # A save sends brand and model together (#1142).
  defp item_line(field, old, new, _tz) when field in ["brand", "model"] do
    if EquipmentItem.same_name?(old, new),
      do: [],
      else: [number_line(String.capitalize(field), old, new)]
  end

  defp item_line("status", old, new, _tz),
    do: ["Status changed from #{item_status(old)} to #{item_status(new)}"]

  defp item_line("where", old, new, _tz), do: ["Moved from #{old} to #{new}"]
  defp item_line("barcode", old, new, _tz), do: [number_line("Barcode", old, new)]
  defp item_line("serial", old, new, _tz), do: [number_line("Serial number", old, new)]
  # No values: notes can hold anything, as an activity's description can.
  defp item_line("notes", _old, _new, _tz), do: ["Notes changed"]
  defp item_line("expires_at", _old, nil, _tz), do: ["Expiry cleared"]
  defp item_line("expires_at", _old, new, tz), do: ["Expiry changed to #{day(new, tz)}"]

  defp item_line("custom_values", _old, %{} = values, _tz) do
    values
    |> Enum.sort()
    |> Enum.map(fn
      {title, nil} -> "#{title} cleared"
      {title, value} -> "#{title} changed to #{value}"
    end)
  end

  defp item_line("cost_per_km_cents", old, new, _tz), do: [cost_line("Cost per km", old, new)]
  defp item_line("cost_per_hour_cents", old, new, _tz), do: [cost_line("Cost per hour", old, new)]
  defp item_line("cost_per_use_cents", old, new, _tz), do: [cost_line("Cost per use", old, new)]
  defp item_line(_field, _old, _new, _tz), do: []

  # As the item page names them, lowercase mid-sentence.
  defp item_status(nil), do: "none"
  defp item_status(status), do: status |> EquipmentItem.status_label() |> String.downcase()

  defp cost_line(label, old, new), do: number_line(label, money(old), money(new))

  # D4H's costs are whole cents.
  defp money(cents) when is_integer(cents),
    do: cents |> Decimal.new() |> Decimal.div(100) |> Service.Format.money()

  defp money(_none), do: nil

  defp member_field(field, _c, _tz) when field in ~w(email phone address),
    do: "Contact details changed"

  defp member_field(field, _c, _tz)
       when field in ~w(primary_emergency_contact secondary_emergency_contact),
       do: "Emergency contact changed"

  # Titles only, never values (#681): see RecordD4HChanges.
  defp member_field("custom_values", c, _tz) do
    case c.new_value["custom_values"] do
      [_ | _] = titles -> "#{Service.Format.and_list(titles)} changed"
      _none -> "Member fields changed"
    end
  end

  defp member_field("name", c, _tz), do: "Name changed from #{from_to(c, "name")}"
  defp member_field("position", c, _tz), do: "Position changed from #{from_to(c, "position")}"

  defp member_field("d4h_status", c, _tz),
    do: "Status changed from #{from_to(c, "d4h_status", &member_status/1)}"

  defp member_field("d4h_permission", c, _tz),
    do: "Access changed from #{from_to(c, "d4h_permission", &permission/1)}"

  defp member_field("joined_at", c, tz),
    do: "Joined date changed to #{day(c.new_value["joined_at"], tz)}"

  defp member_field("left_at", c, tz) do
    case c.new_value["left_at"] do
      nil -> "Back on the team"
      left_at -> "Retired on #{day(left_at, tz)}"
    end
  end

  defp activity_field("title", c, _tz), do: "Title changed from #{from_to(c, "title")}"

  defp activity_field("started_at", c, tz),
    do: "Start changed to #{time(c.new_value["started_at"], tz)}"

  # The form's word, so one tab uses one word.
  defp activity_field("finished_at", c, tz),
    do: "Finish changed to #{time(c.new_value["finished_at"], tz)}"

  defp activity_field("is_published", c, _tz),
    do: if(c.new_value["is_published"], do: "Published", else: "No longer published")

  defp activity_field("tags", c, _tz) do
    case c.new_value["tags"] do
      tags when tags in [nil, []] -> "Tags removed"
      tags -> "Tags changed to #{Enum.join(tags, ", ")}"
    end
  end

  # Kept as text by field title (#681): see RecordD4HChanges.
  defp activity_field("custom_values", c, _tz) do
    (c.new_value["custom_values"] || %{})
    |> Enum.sort()
    |> Enum.map_join(". ", fn
      {title, nil} -> "#{title} cleared"
      {title, value} -> "#{title} changed to #{value}"
    end)
  end

  defp activity_field("deleted_at", c, _tz),
    do: if(c.new_value["deleted_at"], do: "Deleted", else: "Restored")

  defp attendance_subject(%D4HChange{activity: %{title: title}}, :member), do: title
  defp attendance_subject(%D4HChange{member: %{name: name}}, :activity), do: name
  defp attendance_subject(_c, _page), do: "Attendance"

  defp attendance_changes(c) do
    status = if "status" in c.fields, do: [status(c.new_value["status"])], else: []

    times =
      if Enum.any?(~w(started_at finished_at), &(&1 in c.fields)),
        do: ["times changed"],
        else: []

    hours =
      if "duration_in_minutes" in c.fields and times == [],
        do: ["hours changed"],
        else: []

    Enum.join(status ++ times ++ hours, ", ")
  end

  defp row_kind(action)
       when action in [:update_attendance, :create_attendance, :delete_attendance],
       do: :attendance

  defp row_kind(action) when action in [:add_group_member, :remove_group_member],
    do: :group_membership

  defp row_kind(action)
       when action in [:create_equipment_usage, :update_equipment_usage, :delete_equipment_usage],
       do: :equipment

  defp row_kind(_action), do: :record

  # A Change activity save's boxes in the form's order, each with the row keys it sends
  # (SaveActivity). Enough at and Full at are SAR Duty's own and ride on the row (#447).
  @activity_boxes [
    {"Title", ["title"]},
    {"Start", ["started_at"]},
    {"Finish", ["finished_at"]},
    {"Enough at", ["enough_at"]},
    {"Full at", ["full_at"]},
    {"Address", ["place", "location"]},
    {"Tax credit hours", ["hours", "tag_ids"]},
    {"Tracking number", ["tracking_number"]},
    {"Description", ["description"]},
    {"Published", ["published"]}
  ]

  @activity_row_keys Enum.flat_map(@activity_boxes, &elem(&1, 1))

  @doc """
  One change SAR Duty applied, as a sentence, with times in time zone `tz`. An activity's
  add names the numbers it set, and a change says what each box it changed became, a
  sentence each (#447). A row with a key no box sends, or from a chore send, whose old
  value holds only the kind, reads "Details changed in SAR Duty". Every other row is
  describe_row/2.
  """
  def describe_row(%ChangeSetRow{action: :create_activity, new_value: new}, _page, _tz) do
    numbers =
      for {label, key} <- [{"Enough at", "enough_at"}, {"Full at", "full_at"}],
          new[key] != nil,
          do: number_line(label, nil, new[key])

    sentences(["Added in SAR Duty" | numbers])
  end

  def describe_row(
        %ChangeSetRow{action: :update_activity, new_value: new, change_set: %{source: :edit}} =
          row,
        page,
        tz
      ) do
    keys = Map.keys(new)

    if keys != [] and Enum.all?(keys, &(&1 in @activity_row_keys)) do
      old = row.old_value || %{}

      old |> activity_boxes(new, tz) |> sentences()
    else
      describe_row(row, page)
    end
  end

  # An item's Change item and Change fields (#1014) say what changed and to what. A row
  # that changed nothing a sentence names reads "Changed in SAR Duty".
  def describe_row(%ChangeSetRow{action: :update_equipment_item, new_value: new} = row, page, tz) do
    case item_lines(row, Map.keys(new), tz) do
      [] -> describe_row(row, page)
      lines -> sentences(lines)
    end
  end

  def describe_row(%ChangeSetRow{action: :retire_equipment_item, new_value: new}, _page, tz) do
    sentences(
      ["Retired on #{day(new["retired_at"], tz)}"] ++
        if(new["reason"], do: ["Reason: #{new["reason"]}"], else: []) ++
        if(new["note"], do: ["Note: #{new["note"]}"], else: [])
    )
  end

  def describe_row(%ChangeSetRow{action: :attach_equipment_photo}, _page, _tz),
    do: "Photo added"

  def describe_row(%ChangeSetRow{action: :return_equipment_item}, _page, _tz),
    do: "Returned to service"

  def describe_row(%ChangeSetRow{} = row, page, _tz), do: describe_row(row, page)

  # A sentence for each box the row changed, leaving out a box that changed nothing.
  defp activity_boxes(old, new, tz) do
    @activity_boxes
    |> Enum.filter(fn {_label, box_keys} -> Enum.any?(box_keys, &Map.has_key?(new, &1)) end)
    |> Enum.map(fn {label, _keys} -> activity_box(label, old, new, tz) end)
    |> Enum.reject(&is_nil/1)
  end

  defp activity_box("Title", old, new, _tz),
    do: "Title changed from #{blank(old["title"])} to #{blank(new["title"])}"

  defp activity_box("Start", _old, new, tz),
    do: "Start changed to #{time(new["started_at"], tz)}"

  defp activity_box("Finish", _old, new, tz),
    do: "Finish changed to #{time(new["finished_at"], tz)}"

  defp activity_box("Enough at", old, new, _tz),
    do: number_line("Enough at", old["enough_at"], new["enough_at"])

  defp activity_box("Full at", old, new, _tz),
    do: number_line("Full at", old["full_at"], new["full_at"])

  # No values: an address is personal, and a moved pin is a change of address too.
  defp activity_box("Address", _old, _new, _tz), do: "Address changed"

  # Rows from before #447 kept only the tags, which are D4H ids.
  defp activity_box("Tax credit hours", old, %{"hours" => hours}, _tz),
    do: "Tax credit hours changed from #{hours_label(old["hours"])} to #{hours_label(hours)}"

  defp activity_box("Tax credit hours", _old, _new, _tz), do: "Tax credit hours changed"

  # A publish sends "" for none, which D4H needs (#766): no change a person made.
  defp activity_box("Tracking number", old, new, _tz) do
    if blank_to_nil(old["tracking_number"]) == blank_to_nil(new["tracking_number"]),
      do: nil,
      else: number_line("Tracking number", old["tracking_number"], new["tracking_number"])
  end

  defp activity_box("Description", _old, _new, _tz), do: "Description changed"

  defp activity_box("Published", _old, new, _tz),
    do: if(new["published"], do: "Published", else: "No longer published")

  # "Enough at changed from 8 to 10", "Full at set to 14", "Enough at cleared".
  defp number_line(label, old, new) do
    case {blank_to_nil(old), blank_to_nil(new)} do
      {_old, nil} -> "#{label} cleared"
      {nil, new} -> "#{label} set to #{new}"
      {old, new} -> "#{label} changed from #{old} to #{new}"
    end
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  # As the form names them.
  defp hours_label(nil), do: "none"

  defp hours_label(hours),
    do:
      Enum.find_value(ActivityFormViewModel.hours(), hours, fn {label, value} ->
        value == hours && label
      end)

  @doc "One change SAR Duty applied, as a sentence. Activity rows are describe_row/3."
  def describe_row(
        %ChangeSetRow{action: :create_attendance, new_value: %{"status" => "REQUESTED"}} = row,
        page
      ) do
    case page do
      :member ->
        "Added to #{(row.change_set.activity && row.change_set.activity.title) || "an activity"}"

      :activity ->
        "#{(row.member && row.member.name) || "A member"} added"
    end
  end

  # A member's reply (#444) is sent before the start, so it reads in the reply words.
  def describe_row(
        %ChangeSetRow{action: :update_attendance, change_set: %{source: :member}} = row,
        page
      ) do
    yes? = row.new_value["status"] == "ATTENDING"

    case page do
      :member ->
        title = (row.change_set.activity && row.change_set.activity.title) || "an activity"
        if yes?, do: "Signed up for #{title}", else: "Can't make it to #{title}"

      :activity ->
        name = (row.member && row.member.name) || "A member"
        if yes?, do: "#{name} signed up", else: "#{name} can't make it"
    end
  end

  def describe_row(%ChangeSetRow{action: action} = row, page)
      when action in [:update_attendance, :create_attendance] do
    subject =
      case page do
        :member -> row.change_set.activity && row.change_set.activity.title
        :activity -> row.member && row.member.name
      end

    "#{subject || "Attendance"} set to #{status(row.new_value["status"])}"
  end

  def describe_row(%ChangeSetRow{action: :delete_attendance} = row, :member),
    do:
      "Removed from #{(row.change_set.activity && row.change_set.activity.title) || "an activity"}"

  def describe_row(%ChangeSetRow{action: :delete_attendance} = row, :activity),
    do: "#{(row.member && row.member.name) || "Attendance"} removed"

  def describe_row(%ChangeSetRow{action: :publish_activity} = row, _page),
    do:
      if(row.new_value["published"],
        do: "Published by SAR Duty",
        else: "Made a draft by SAR Duty"
      )

  def describe_row(%ChangeSetRow{action: :create_equipment_usage} = row, _page),
    do: "#{row.new_value["title"] || "An item"} added to equipment"

  def describe_row(%ChangeSetRow{action: :update_equipment_usage} = row, _page) do
    key = if row.new_value["km"], do: "km", else: "minutes"
    from = usage_amount(key, row.old_value[key])
    "#{row.new_value["title"] || "An item"}: #{from} → #{usage_amount(key, row.new_value[key])}"
  end

  def describe_row(%ChangeSetRow{action: :delete_equipment_usage} = row, _page),
    do: "#{row.old_value["title"] || "An item"} removed from equipment"

  def describe_row(%ChangeSetRow{action: :set_activity_tags} = row, _page) do
    added = row.new_value["titles"] || []
    removed = row.new_value["removed_titles"] || []

    [
      if(added != [], do: "Tags added: #{Enum.join(added, ", ")}"),
      if(removed != [], do: "Tags removed: #{Enum.join(removed, ", ")}")
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(". ")
  end

  def describe_row(%ChangeSetRow{action: action}, _page)
      when action in [:create_member, :create_equipment_item],
      do: "Added in SAR Duty"

  # Says what changed, never the values (#423).
  def describe_row(%ChangeSetRow{action: :update_member, new_value: %{} = new}, _page) do
    new
    |> Map.keys()
    |> Enum.map(&updated_part/1)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map_join(". ", &"#{&1} changed in SAR Duty")
  end

  def describe_row(%ChangeSetRow{action: :retire_member}, _page),
    do: "Marked as retired in SAR Duty"

  def describe_row(%ChangeSetRow{action: :set_member_photo}, _page),
    do: "Photo changed in SAR Duty"

  def describe_row(%ChangeSetRow{action: :remove_member_photo}, _page),
    do: "Photo removed in SAR Duty"

  def describe_row(%ChangeSetRow{action: :set_team_logo}, _page),
    do: "Logo changed in SAR Duty"

  def describe_row(%ChangeSetRow{action: :remove_team_logo}, _page),
    do: "Logo removed in SAR Duty"

  def describe_row(%ChangeSetRow{action: :rejoin_member}, _page),
    do: "Marked as rejoined in SAR Duty"

  # Change fields (#705) sends the custom fields alone.
  def describe_row(%ChangeSetRow{action: :update_activity, new_value: new}, _page)
      when map_size(new) == 1 and is_map_key(new, "custom_values"),
      do: "Fields changed in SAR Duty"

  def describe_row(%ChangeSetRow{action: :update_activity}, _page),
    do: "Details changed in SAR Duty"

  def describe_row(%ChangeSetRow{action: :delete_activity}, _page), do: "Deleted in SAR Duty"

  def describe_row(%ChangeSetRow{action: :award_qualification} = row, _page),
    do: "#{row.new_value["title"] || "A qualification"} awarded in SAR Duty"

  def describe_row(%ChangeSetRow{action: :attach_award_document} = row, _page),
    do: "Certificate for #{row.new_value["title"] || "a qualification"} added in SAR Duty"

  def describe_row(%ChangeSetRow{action: :remove_award} = row, _page),
    do: "#{row.old_value["title"] || "A qualification"} removed in SAR Duty"

  def describe_row(%ChangeSetRow{action: action}, _page)
      when action in [
             :create_qualification,
             :update_qualification,
             :delete_qualification,
             :create_group,
             :update_group,
             :update_equipment_item,
             :delete_equipment_item
           ],
      do: "Changed in SAR Duty"

  # "Deleted MIT 2026: 14 members; rules: In MIT Applicants, Not in LOA" (#651). Rows
  # from before kept only the title.
  def describe_row(
        %ChangeSetRow{action: :delete_group, old_value: %{"members" => members} = old},
        _page
      ) do
    count = members |> length() |> Service.Format.count(one: "%d member", many: "%d members")

    case old["rules"] || [] do
      [] -> "Deleted #{old["title"]}: #{count}"
      rules -> "Deleted #{old["title"]}: #{count}; rules: #{Enum.join(rules, ", ")}"
    end
  end

  def describe_row(%ChangeSetRow{action: :delete_group} = row, _page),
    do: "Deleted #{row.old_value["title"]}"

  def describe_row(%ChangeSetRow{action: :add_group_member} = row, _page),
    do: "Added to the #{row_group(row)} group"

  def describe_row(%ChangeSetRow{action: :remove_group_member} = row, _page),
    do: "Removed from the #{row_group(row)} group"

  defp row_group(%ChangeSetRow{change_set: %{group: %{title: title}}}), do: title
  defp row_group(_row), do: "deleted"

  @doc "Where a change set came from, as people say it."
  def source_label(:door), do: "Take attendance"
  def source_label(:group_rule), do: "group rule"
  def source_label(:attendance_import), do: "import attendance"
  def source_label(:agent), do: "AI agent"
  def source_label(:edit), do: "edit"
  def source_label(:member), do: "the member"
  def source_label(:equipment), do: "equipment"
  def source_label(:template), do: "template"
  def source_label(:invite), do: "Add members"
  def source_label(:remove), do: "Remove members"
  def source_label(:change_attendance), do: "Change attendance"
  def source_label(:tags), do: "tags"
  def source_label(:chores), do: "chores"
  def source_label(:certificates), do: "certificates"
  def source_label(:checks), do: "checks"
  def source_label(:batches), do: "equipment batch"

  defp qualification(%D4HChange{label: label}) when is_binary(label), do: label
  defp qualification(_c), do: "A qualification"

  defp group(%D4HChange{label: label}) when is_binary(label), do: label
  defp group(_c), do: "deleted"

  defp expiry(nil, _tz), do: "No expiry."
  defp expiry(ends_at, tz), do: "Expires #{day(ends_at, tz)}."

  defp from_to(c, field, label \\ &blank/1),
    do: "#{label.(c.old_value[field])} to #{label.(c.new_value[field])}"

  defp blank(nil), do: "none"
  defp blank(""), do: "none"
  defp blank(value), do: to_string(value)

  defp member_status(nil), do: "none"
  defp member_status(status), do: status |> String.downcase() |> String.replace("_", " ")

  defp permission(nil), do: "none"
  defp permission(level), do: Member.permission_label(level)

  # The copy holds D4H's status lowercased and change sets hold it as D4H sends it.
  defp status(nil), do: "unknown"

  defp status(status) do
    case String.downcase(status) do
      "attending" -> "attended"
      other -> String.replace(other, "_", " ")
    end
  end

  # Values are stored as ISO 8601 in UTC and shown in the team's time zone.
  defp day(nil, _tz), do: "none"
  defp day(iso, tz), do: iso |> parse() |> Service.Format.date_short(tz)

  defp time(nil, _tz), do: "none"
  defp time(iso, tz), do: iso |> parse() |> Service.Format.datetime_short(tz)

  defp parse(iso) do
    {:ok, datetime, _offset} = DateTime.from_iso8601(iso)
    datetime
  end

  defp sentences(parts), do: Enum.join(parts, ". ")

  defp updated_part(key) when key in ~w(primary_emergency_contact secondary_emergency_contact),
    do: "Emergency contact"

  defp updated_part(key) when key in ~w(email phone address), do: "Contact details"
  defp updated_part("custom_values"), do: "Fields"
  defp updated_part(_key), do: "Details"

  # A usage row's km or minutes, as its Used column shows them.
  defp usage_amount("km", km) when is_integer(km) and km > 0, do: Service.Format.km(km)

  defp usage_amount("minutes", minutes) when is_integer(minutes) and minutes > 0,
    do: Service.Format.duration(minutes)

  defp usage_amount(_key, _value), do: "none"
end
