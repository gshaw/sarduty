defmodule App.Operation.ApplyChangeSet do
  alias App.Accounts.User
  alias App.Adapter.D4H
  alias App.Model.ChangeSet
  alias App.Model.ChangeSetRow
  alias App.Model.SafetyReport
  alias App.Model.Team
  alias App.Repo

  # The one place SAR Duty writes to D4H (#174). A test fails if any other module calls
  # D4H's write functions. Before writing it reads D4H fresh, and a row whose D4H record
  # changed since it was proposed is skipped rather than overwritten, except a member's
  # reply (#444). Each row records D4H's answer. Writes don't retry; a failed row stays
  # failed and applying the set again tries it once more.

  # Writes for a team on SAR Duty Records (docs/records.md), from App.Operation.ApplyEdit.
  # Each changes the record its row names; nothing is read first.
  @edits [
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
    :create_qualification,
    :update_qualification,
    :delete_qualification,
    :award_qualification,
    :attach_award_document,
    :remove_award,
    :create_group,
    :update_group,
    :delete_group,
    :create_equipment_item,
    :update_equipment_item,
    :delete_equipment_item,
    :retire_equipment_item,
    :return_equipment_item,
    :create_location_bookmark,
    :update_location_bookmark,
    :delete_location_bookmark,
    # The team's own field values (#1056 step 5), on D4H or Records.
    :update_team
  ]

  # A team's own custom fields, their choices, and bundles (#1056), on D4H or Records.
  # Nothing is read first.
  @field_writes [
    :create_custom_field,
    :update_custom_field,
    :delete_custom_field,
    :create_custom_field_option,
    :update_custom_field_option,
    :create_resource_bundle
  ]

  # A safety report (#841), with its photos and approval, from the report's own page;
  # nothing is read first.
  @safety_report_writes [
    :create_safety_report,
    :update_safety_report,
    :attach_safety_report_document,
    :approve_safety_report,
    :unapprove_safety_report
  ]

  # Nothing is read first: the caller planned these from the copy, and writes it after
  # each applied row.
  @equipment_list_writes %{
    rename_equipment_brand: {:rename, :brand},
    merge_equipment_brand: {:merge, :brand},
    delete_equipment_brand: {:delete, :brand},
    rename_equipment_model: {:rename, :model},
    merge_equipment_model: {:merge, :model},
    delete_equipment_model: {:delete, :model},
    rename_equipment_place: {:rename, :place},
    delete_equipment_place: {:delete, :place},
    create_equipment_kind: {:create, :kind},
    rename_equipment_kind: {:rename, :kind},
    delete_equipment_kind: {:delete, :kind}
  }

  @equipment_list_actions Map.keys(@equipment_list_writes)

  # An equipment batch (#1224) is checked against a fresh copy before its first write, and
  # each of its sets is one row that names ids D4H gave for the rows before it, so nothing
  # is read first.
  @batch_writes [
    :create_equipment_place,
    :create_equipment_group,
    :create_equipment_kind,
    :create_equipment_item,
    :attach_equipment_photo
  ]

  # A whiteboard note (#515) is changed as it was on the page; nothing is read first.
  @whiteboard [:create_whiteboard_note, :update_whiteboard_note, :delete_whiteboard_note]

  @doc """
  Applies the set's proposed and failed rows. `{:ok, rows}` with each row as recorded;
  `{:error, :no_team_key}`, `{:error, :deleted}` or `{:error, :published}` for an
  activity that can't change, or `{:error, %D4H.Error{}}` when D4H can't be read.

  `user` is nil only for a member's reply from a reminder's link (#444), which needs no
  login.

  `photo:` in `opts` is the image a `:set_member_photo` row sends. The row never holds
  it, so a photo is never kept in SAR Duty. An `:attach_equipment_photo` row sends it
  too (#1224). `logo:` is the PNG a `:set_team_logo` row
  sends (#1075). `document:` is the certificate an
  `:attach_award_document` row sends, `%{bytes:, filename:, content_type:}` (#493).
  `documents:` are a safety report's photos and PDFs (#841), the same maps keyed by the
  `file_id` each `:attach_safety_report_document` row names. `recorded:` gets each row as
  it's recorded, before the next is sent.
  """
  def call(team, change_set, user, now, opts \\ [])

  def call(%Team{} = team, %ChangeSet{team_id: team_id} = change_set, user, now, opts)
      when team_id == team.id and (is_nil(user) or is_struct(user, User)) do
    change_set = Repo.preload(change_set, [:activity, :rows])

    with :ok <- check_team(team),
         d4h = D4H.build_context_from_team(team),
         {:ok, current} <- read_current(d4h, change_set) do
      rows = apply_rows(team, d4h, change_set, current, now, opts)
      ChangeSet.mark_applied!(change_set, user, now)
      {:ok, rows}
    end
  end

  # Rows go in order, so one can use the activity (#341) or the award (#493) an earlier
  # row created.
  defp apply_rows(team, d4h, change_set, current, now, opts) do
    {rows, _created} =
      change_set.rows
      |> Enum.filter(&(&1.status in [:proposed, :failed]))
      |> Enum.map_reduce(created_before(change_set.rows), fn row, created ->
        row = with_created(row, created)

        result =
          if created[:stopped],
            do: {:failed, "A step before this one did not go, so this was not sent."},
            else:
              d4h |> apply_row(row, change_set.source, current, opts) |> failure_text(row, team)

        recorded = record!(row, result, now)
        if on_recorded = opts[:recorded], do: on_recorded.(recorded)
        {recorded, created |> created(recorded) |> stopped(change_set.source, recorded)}
      end)

    rows
  end

  defp record!(row, {:failed, text, error}, now),
    do: %{ChangeSetRow.record!(row, {:failed, text}, now) | answer: error}

  defp record!(row, result, now), do: ChangeSetRow.record!(row, result, now)

  # What the set created on an earlier apply, for its rows that failed then.
  defp created_before(rows), do: Enum.reduce(rows, %{}, &created(&2, &1))

  # A safety report's steps go in order and each needs the one before (#841): approving
  # one whose photos didn't go would lock them out, and changing one D4H didn't unapprove
  # is refused. So the first that doesn't go stops the rest.
  defp stopped(created, :safety_reports, %ChangeSetRow{status: status})
       when status in [:failed, :skipped],
       do: Map.put(created, :stopped, true)

  # A brand's merge or delete is several writes, each needing the one before (#1149).
  defp stopped(created, :edit, %ChangeSetRow{action: action, status: status})
       when action in @equipment_list_actions and status in [:failed, :skipped],
       do: Map.put(created, :stopped, true)

  defp stopped(created, _source, _row), do: created

  defp created(created, %ChangeSetRow{action: :create_safety_report, status: :applied} = row),
    do: Map.put(created, :safety_report, row.d4h_record_id)

  defp created(created, %ChangeSetRow{action: :create_activity, status: :applied} = row),
    do: Map.put(created, :activity, row.d4h_record_id)

  defp created(created, %ChangeSetRow{action: :award_qualification, status: :applied} = row),
    do: Map.put(created, :award, row.d4h_record_id)

  defp created(created, %ChangeSetRow{action: :create_resource_bundle, status: :applied} = row),
    do: Map.put(created, :bundle, row.d4h_record_id)

  defp created(created, _row), do: created

  defp with_created(%ChangeSetRow{action: :attach_award_document} = row, created) do
    if ChangeSetRow.created_in_set?(row) and created[:award],
      do: ChangeSetRow.fill_award!(row, created[:award]),
      else: row
  end

  defp with_created(%ChangeSetRow{action: action} = row, created)
       when action in [:create_custom_field, :update_custom_field] do
    if ChangeSetRow.created_in_set?(row) and created[:bundle],
      do: ChangeSetRow.fill_bundle!(row, created[:bundle]),
      else: row
  end

  defp with_created(%ChangeSetRow{action: action} = row, created)
       when action in @safety_report_writes do
    if ChangeSetRow.created_in_set?(row) and created[:safety_report],
      do: ChangeSetRow.fill_safety_report!(row, created[:safety_report]),
      else: row
  end

  defp with_created(row, created) do
    if ChangeSetRow.created_in_set?(row) and created[:activity],
      do: ChangeSetRow.fill_activity!(row, created[:activity]),
      else: row
  end

  defp check_team(%Team{d4h_access_key: nil}), do: {:error, :no_team_key}
  defp check_team(%Team{}), do: :ok

  # SAR Duty owns a chore event and rebuilds it on each send (#341), so D4H is not read
  # for conflicts: the set read the event's attendance as it was planned, for ids.
  defp read_current(_d4h, %ChangeSet{source: :chores}), do: {:ok, :owned}

  defp read_current(_d4h, %ChangeSet{source: :safety_reports}), do: {:ok, :safety_report}

  defp read_current(_d4h, %ChangeSet{source: :batches}), do: {:ok, :batch}

  # A certificate's set reads the member's awards now: D4H can't remove an award, so one
  # it has already is never sent twice (#493).
  defp read_current(d4h, %ChangeSet{source: :certificates, rows: rows}) do
    case Enum.find(rows, &(&1.action == :award_qualification and &1.status != :applied)) do
      nil -> {:ok, {:awards, []}}
      row -> {:ok, {:awards, D4H.fetch_member_awards(d4h, row.new_value["d4h_member_id"])}}
    end
  rescue
    error in D4H.Error -> {:error, error}
    error in Req.TransportError -> {:error, error |> Exception.message() |> D4H.Error.exception()}
  end

  # An attendance set reads the activity's rows now, and D4H's published flag, since
  # attendance on a published activity is locked.
  defp read_current(_d4h, %ChangeSet{activity: nil}), do: {:ok, nil}

  defp read_current(_d4h, %ChangeSet{activity: %{deleted_at: %DateTime{}}}),
    do: {:error, :deleted}

  # An edit changes the record its row names, whatever D4H holds now.
  defp read_current(_d4h, %ChangeSet{source: :edit}), do: {:ok, nil}

  # An equipment set reads the activity's usages now. D4H takes equipment on a published
  # activity, so the published flag doesn't matter.
  defp read_current(d4h, %ChangeSet{source: :equipment, activity: activity}),
    do: D4H.fetch_activity_equipment_usages(d4h, activity.d4h_activity_id)

  # A tags set reads the activity's tags now, so a change made in D4H since the page
  # opened isn't overwritten. D4H takes tags on a published activity.
  defp read_current(d4h, %ChangeSet{source: :tags, activity: activity}) do
    with {:ok, ids} <-
           D4H.fetch_activity_tag_ids(d4h, activity.d4h_activity_id, activity.activity_kind) do
      {:ok, {:tags, ids |> Enum.uniq() |> Enum.sort()}}
    end
  end

  defp read_current(d4h, %ChangeSet{activity: activity}) do
    case D4H.fetch_activity_published(d4h, activity.d4h_activity_id, activity.activity_kind) do
      {:ok, false} -> D4H.fetch_attendance_infos(d4h, activity.d4h_activity_id)
      {:ok, true} -> {:error, :published}
      error -> error
    end
  end

  defp apply_row(d4h, row, source, current, opts) do
    case check(row, current, source) do
      :ok -> write(d4h, row, opts)
      skip -> skip
    end
  end

  defp write_list(d4h, {:rename, list}, row) do
    d4h
    |> D4H.rename_equipment_record(list, row.d4h_record_id, row.new_value["title"])
    |> record_result(& &1)
  end

  defp write_list(d4h, {:merge, list}, row) do
    d4h
    |> D4H.merge_equipment_records(list, row.d4h_record_id, row.new_value["d4h_destination_id"])
    |> record_result(fn _id -> row.d4h_record_id end)
  end

  defp write_list(d4h, {:delete, list}, row),
    do: d4h |> D4H.delete_equipment_record(list, row.d4h_record_id) |> record_result(& &1)

  defp write(d4h, %ChangeSetRow{action: :set_member_photo} = row, opts) do
    case opts[:photo] do
      nil ->
        {:failed, "Upload the photo again."}

      # Records answers with the member and D4H with a document (#1028), so the row keeps
      # the member's id. A refusal goes to failure_text/3, which names who refused.
      bytes ->
        d4h |> D4H.set_member_photo(row.d4h_record_id, bytes) |> photo_result(row)
    end
  end

  defp write(d4h, %ChangeSetRow{action: :attach_equipment_photo} = row, opts) do
    case opts[:photo] do
      nil ->
        {:failed, "SAR Duty couldn't read the photo just now. Try again."}

      bytes ->
        %{"d4h_equipment_id" => id, "title" => title, "profile" => profile?} = row.new_value

        d4h
        |> D4H.upload_equipment_photo(id, %{title: title, bytes: bytes, profile?: profile?})
        |> record_result(& &1)
        |> photo_document(id)
    end
  end

  # The logo, like a photo, rides in `opts` and is never kept on the row (#1075).
  defp write(d4h, %ChangeSetRow{action: :set_team_logo} = row, opts) do
    case opts[:logo] do
      nil -> {:failed, "Upload the logo again."}
      bytes -> d4h |> D4H.set_team_logo(bytes) |> photo_result(row)
    end
  end

  defp write(d4h, %ChangeSetRow{action: :award_qualification, new_value: new_value}, _opts) do
    d4h
    |> D4H.award_qualification(
      new_value["d4h_qualification_id"],
      new_value["d4h_member_id"],
      new_value["starts_at"],
      new_value["ends_at"]
    )
    |> record_result(& &1.d4h_award_id)
  end

  defp write(d4h, %ChangeSetRow{action: :attach_award_document, new_value: new_value}, opts) do
    case opts[:document] do
      nil ->
        {:failed, "Send the certificate again."}

      document ->
        file = Map.put(document, :title, "#{new_value["title"]} certificate")

        d4h
        |> D4H.upload_document(new_value["d4h_award_id"], file)
        |> record_result(& &1.d4h_document_id)
    end
  end

  defp write(
         d4h,
         %ChangeSetRow{action: :attach_safety_report_document, new_value: new_value},
         opts
       ) do
    case opts[:documents][new_value["file_id"]] do
      # The store lost it, so no send brings it back.
      :gone ->
        if new_value["file_id"] in List.wrap(opts[:without]),
          do: {:applied, nil},
          else: {:failed, SafetyReport.lost_text(new_value["file_name"])}

      nil ->
        {:failed, "SAR Duty couldn't read the file just now. Send again."}

      document ->
        file = Map.put(document, :title, document.filename)

        d4h
        |> D4H.upload_safety_report_document(new_value["d4h_safety_report_id"], file)
        |> record_result(& &1.d4h_document_id)
    end
  end

  defp write(d4h, row, _opts), do: write(d4h, row)

  @doc """
  Whether a row of a set from `source` can still be written. A member's reply (#444) is
  their latest tap, so it wins over whatever D4H holds now: only a row gone from D4H
  stops it. Every other row goes through `check/2`.
  """
  def check(%ChangeSetRow{action: :update_attendance} = row, current, :member) do
    if Enum.any?(current, &(&1.d4h_attendance_id == row.d4h_record_id)),
      do: :ok,
      else: {:skipped, "The attendance row was deleted."}
  end

  def check(row, current, _source), do: check(row, current)

  @doc """
  Whether a row can still be written, given D4H's attendance rows `current` (nil for a
  group set). `:ok`, or `{:skipped, text}` when D4H changed the record first.
  """
  def check(%ChangeSetRow{} = row, :owned) do
    if ChangeSetRow.created_in_set?(row) and is_nil(row.new_value["d4h_activity_id"]),
      do: {:failed, "The event was not added, so this was not sent."},
      else: :ok
  end

  def check(%ChangeSetRow{action: :update_attendance} = row, current) do
    case Enum.find(current, &(&1.d4h_attendance_id == row.d4h_record_id)) do
      nil ->
        {:skipped, "The attendance row was deleted. Review again."}

      info ->
        if info.status == row.old_value["status"],
          do: :ok,
          else: {:skipped, "This changed since you reviewed it. Review again."}
    end
  end

  def check(%ChangeSetRow{action: :create_attendance} = row, current) do
    if Enum.any?(current, &(&1.d4h_member_id == row.new_value["d4h_member_id"])),
      do: {:skipped, "This member has attendance now. Review again."},
      else: :ok
  end

  # A row gone already is done, as D4H.delete_attendance/2 takes a 404 (#704).
  def check(%ChangeSetRow{action: :delete_attendance} = row, current) when is_list(current) do
    old_status = row.old_value["status"]

    case Enum.find(current, &(&1.d4h_attendance_id == row.d4h_record_id)) do
      nil -> :ok
      %{status: ^old_status} -> :ok
      _changed -> {:skipped, "This changed since you reviewed it. Review again."}
    end
  end

  def check(%ChangeSetRow{action: action}, nil)
      when action in [:add_group_member, :remove_group_member],
      do: :ok

  # D4H would take a second usage of the same item and count it twice.
  def check(%ChangeSetRow{action: :create_equipment_usage} = row, current) do
    if Enum.any?(current, &(&1.d4h_equipment_id == row.new_value["d4h_equipment_id"])),
      do: {:skipped, "This item is on the activity already."},
      else: :ok
  end

  def check(%ChangeSetRow{action: action} = row, current)
      when action in [:update_equipment_usage, :delete_equipment_usage] do
    if Enum.any?(current, &(&1.d4h_equipment_usage_id == row.d4h_record_id)),
      do: :ok,
      else: {:skipped, "This item is off the activity already."}
  end

  def check(%ChangeSetRow{action: action}, :batch) when action in @batch_writes, do: :ok

  def check(%ChangeSetRow{action: action}, nil) when action in @edits, do: :ok

  # A field goes in the bundle its set adds first, or not at all (#1056).
  def check(%ChangeSetRow{action: action, new_value: new_value} = row, nil)
      when action in @field_writes do
    if ChangeSetRow.created_in_set?(row) and is_nil(new_value["d4h_bundle_id"]),
      do: {:failed, "The bundle was not added, so the field was not sent."},
      else: :ok
  end

  def check(%ChangeSetRow{action: action}, nil) when action in @whiteboard, do: :ok

  def check(%ChangeSetRow{action: action}, nil) when action in @equipment_list_actions, do: :ok

  # A photo or the approval goes on the report its set writes first, or not at all (#841).
  def check(%ChangeSetRow{action: action, new_value: new_value} = row, :safety_report)
      when action in @safety_report_writes do
    if ChangeSetRow.created_in_set?(row) and is_nil(new_value["d4h_safety_report_id"]),
      do: {:failed, "The report was not written, so this was not sent."},
      else: :ok
  end

  # The same qualification from the same day: D4H can't remove an award, so a second
  # would stay (#493). The row starts at midnight on the team's clock, which falls on the
  # same UTC date, the day D4H keeps (D4H.Parse.day_text/1).
  def check(%ChangeSetRow{action: :award_qualification, new_value: new_value}, {:awards, awards}) do
    starts_on = new_value["starts_at"] |> time() |> DateTime.to_date()

    if Enum.any?(awards, fn award ->
         award.d4h_qualification_id == new_value["d4h_qualification_id"] and
           D4H.QualificationAward.starts_on?(award, starts_on)
       end),
       do: {:skipped, "This member has this award already."},
       else: :ok
  end

  def check(%ChangeSetRow{action: :attach_award_document, new_value: new_value}, {:awards, _}) do
    if new_value["d4h_award_id"],
      do: :ok,
      else: {:failed, "The award was not added, so the certificate was not sent."}
  end

  def check(%ChangeSetRow{action: :set_activity_tags} = row, {:tags, ids}) do
    if ids == row.old_value["tag_ids"],
      do: :ok,
      else: {:skipped, "The tags changed since the page opened. Open it again."}
  end

  # An equipment set's tag row was read from D4H as the set was planned, a moment before.
  def check(%ChangeSetRow{action: :set_activity_tags}, _current), do: :ok

  defp write(d4h, %ChangeSetRow{action: :update_attendance, new_value: new_value} = row) do
    d4h
    |> D4H.set_attendance(
      row.d4h_record_id,
      new_value["status"],
      time(new_value["starts_at"]),
      time(new_value["ends_at"])
    )
    |> attendance_result()
  end

  defp write(d4h, %ChangeSetRow{action: :create_attendance, new_value: new_value}) do
    d4h
    |> D4H.create_attendance(
      new_value["d4h_activity_id"],
      new_value["d4h_member_id"],
      time(new_value["starts_at"]),
      time(new_value["ends_at"]),
      new_value["status"] || "ATTENDING"
    )
    |> attendance_result()
  end

  defp write(d4h, %ChangeSetRow{action: :delete_attendance} = row) do
    case D4H.delete_attendance(d4h, row.d4h_record_id) do
      :ok -> {:applied, row.d4h_record_id}
      {:error, error} -> {:failed, error}
    end
  end

  defp write(d4h, %ChangeSetRow{action: :publish_activity} = row) do
    case D4H.publish_activity(
           d4h,
           row.old_value["kind"],
           row.d4h_record_id,
           row.new_value["published"]
         ) do
      {:ok, id} -> {:applied, id}
      {:error, error} -> {:failed, error}
    end
  end

  defp write(d4h, %ChangeSetRow{action: :add_group_member, new_value: new_value}) do
    case D4H.add_group_member(d4h, new_value["d4h_group_id"], new_value["d4h_member_id"]) do
      {:ok, membership} -> {:applied, membership.d4h_group_membership_id}
      {:error, error} -> {:failed, error}
    end
  end

  defp write(d4h, %ChangeSetRow{action: :remove_group_member} = row) do
    case D4H.remove_group_membership(d4h, row.d4h_record_id) do
      :ok -> {:applied, row.d4h_record_id}
      {:error, error} -> {:failed, error}
    end
  end

  defp write(d4h, %ChangeSetRow{action: :create_equipment_usage, new_value: new_value}) do
    case D4H.create_equipment_usage(
           d4h,
           new_value["d4h_activity_id"],
           new_value["d4h_equipment_id"],
           new_value["minutes"],
           new_value["km"]
         ) do
      {:ok, usage} -> {:applied, usage.d4h_equipment_usage_id}
      {:error, error} -> {:failed, error}
    end
  end

  defp write(d4h, %ChangeSetRow{action: :update_equipment_usage} = row) do
    %{"minutes" => minutes, "km" => km} = row.new_value

    case D4H.update_equipment_usage(d4h, row.d4h_record_id, minutes, km) do
      {:ok, _usage} -> {:applied, row.d4h_record_id}
      {:error, error} -> {:failed, error}
    end
  end

  defp write(d4h, %ChangeSetRow{action: :delete_equipment_usage} = row) do
    case D4H.delete_equipment_usage(d4h, row.d4h_record_id) do
      :ok -> {:applied, row.d4h_record_id}
      {:error, error} -> {:failed, error}
    end
  end

  defp write(d4h, %ChangeSetRow{action: :set_activity_tags} = row) do
    kind = row.old_value["kind"]

    case D4H.set_activity_tags(d4h, kind, row.d4h_record_id, row.new_value["tag_ids"]) do
      {:ok, _activity} -> {:applied, row.d4h_record_id}
      {:error, error} -> {:failed, error}
    end
  end

  defp write(d4h, %ChangeSetRow{action: :create_member, new_value: new_value}),
    do: d4h |> D4H.create_member(new_value) |> record_result(& &1.d4h_member_id)

  defp write(d4h, %ChangeSetRow{action: :update_member} = row),
    do:
      d4h
      |> D4H.update_member(row.d4h_record_id, row.new_value)
      |> record_result(& &1.d4h_member_id)

  defp write(d4h, %ChangeSetRow{action: :update_team} = row),
    do: d4h |> D4H.update_team(row.new_value) |> record_result(& &1.d4h_team_id)

  defp write(d4h, %ChangeSetRow{action: :retire_member} = row),
    do:
      d4h
      |> D4H.retire_member(row.d4h_record_id, row.new_value["left_at"])
      |> record_result(& &1.d4h_member_id)

  defp write(d4h, %ChangeSetRow{action: :rejoin_member} = row),
    do: d4h |> D4H.rejoin_member(row.d4h_record_id) |> record_result(& &1.d4h_member_id)

  defp write(d4h, %ChangeSetRow{action: :remove_member_photo} = row),
    do: d4h |> D4H.remove_member_photo(row.d4h_record_id) |> photo_result(row)

  defp write(d4h, %ChangeSetRow{action: :remove_team_logo} = row),
    do: d4h |> D4H.remove_team_logo() |> photo_result(row)

  # An activity's kind is in a create's new_value, and in the old_value of a change.
  defp write(d4h, %ChangeSetRow{action: :create_activity, new_value: new_value}) do
    d4h
    |> D4H.create_activity(new_value["kind"], Map.delete(new_value, "kind"))
    |> record_result(& &1.d4h_activity_id)
  end

  defp write(d4h, %ChangeSetRow{action: :update_activity} = row) do
    d4h
    |> D4H.update_activity(row.old_value["kind"], row.d4h_record_id, row.new_value)
    |> record_result(& &1.d4h_activity_id)
  end

  defp write(d4h, %ChangeSetRow{action: :delete_activity} = row) do
    d4h
    |> D4H.delete_activity(row.old_value["kind"], row.d4h_record_id)
    |> record_result(& &1)
  end

  defp write(d4h, %ChangeSetRow{action: :create_qualification, new_value: new_value}),
    do:
      d4h
      |> D4H.create_qualification(new_value["title"])
      |> record_result(& &1.d4h_qualification_id)

  defp write(d4h, %ChangeSetRow{action: :update_qualification} = row) do
    d4h
    |> D4H.update_qualification(row.d4h_record_id, row.new_value["title"])
    |> record_result(& &1.d4h_qualification_id)
  end

  defp write(d4h, %ChangeSetRow{action: :delete_qualification} = row),
    do: d4h |> D4H.delete_qualification(row.d4h_record_id) |> record_result(& &1)

  defp write(d4h, %ChangeSetRow{action: :remove_award} = row),
    do: d4h |> D4H.remove_award(row.d4h_record_id) |> record_result(& &1)

  defp write(d4h, %ChangeSetRow{action: :create_group, new_value: new_value}),
    do: d4h |> D4H.create_group(new_value["title"]) |> record_result(& &1.d4h_group_id)

  defp write(d4h, %ChangeSetRow{action: :update_group} = row),
    do:
      d4h
      |> D4H.update_group(row.d4h_record_id, row.new_value["title"])
      |> record_result(& &1.d4h_group_id)

  defp write(d4h, %ChangeSetRow{action: :delete_group} = row),
    do: d4h |> D4H.delete_group(row.d4h_record_id) |> record_result(& &1)

  defp write(d4h, %ChangeSetRow{action: :create_equipment_item, new_value: new_value}),
    do:
      d4h
      |> D4H.create_equipment_item(new_value)
      |> answer_result(& &1.d4h_equipment_id)

  defp write(d4h, %ChangeSetRow{action: :update_equipment_item} = row) do
    d4h
    |> D4H.update_equipment_item(row.d4h_record_id, row.new_value)
    |> answer_result(& &1.d4h_equipment_id, row)
  end

  defp write(d4h, %ChangeSetRow{action: :delete_equipment_item} = row),
    do: d4h |> D4H.delete_equipment_item(row.d4h_record_id) |> record_result(& &1)

  defp write(d4h, %ChangeSetRow{action: :retire_equipment_item} = row),
    do:
      d4h
      |> D4H.retire_equipment_item(row.d4h_record_id, row.new_value)
      |> record_result(fn _item -> row.d4h_record_id end)

  defp write(d4h, %ChangeSetRow{action: :return_equipment_item} = row),
    do:
      d4h
      |> D4H.return_equipment_item(row.d4h_record_id)
      |> record_result(fn _item -> row.d4h_record_id end)

  defp write(d4h, %ChangeSetRow{action: :create_equipment_place, new_value: new_value}),
    do: d4h |> D4H.create_equipment_place(new_value["title"]) |> record_result(& &1)

  defp write(d4h, %ChangeSetRow{action: :create_equipment_group, new_value: new_value}),
    do: d4h |> D4H.create_equipment_group(new_value["title"]) |> record_result(& &1)

  defp write(
         d4h,
         %ChangeSetRow{action: :create_equipment_kind, new_value: %{"d4h_group_id" => id} = new}
       ) do
    d4h
    |> D4H.create_equipment_kind_in(id, new["title"], new["item_type"])
    |> record_result(& &1.d4h_kind_id)
  end

  defp write(d4h, %ChangeSetRow{action: :create_equipment_kind, new_value: new_value}) do
    d4h
    |> D4H.create_equipment_kind(new_value["title"], new_value["item_type"])
    |> answer_result(& &1.d4h_kind_id)
  end

  defp write(d4h, %ChangeSetRow{action: action} = row) when action in @equipment_list_actions,
    do: write_list(d4h, Map.fetch!(@equipment_list_writes, action), row)

  defp write(d4h, %ChangeSetRow{action: :create_whiteboard_note, new_value: new_value}),
    do:
      d4h
      |> D4H.create_whiteboard_note(new_value)
      |> record_result(& &1.d4h_whiteboard_note_id)

  defp write(d4h, %ChangeSetRow{action: :update_whiteboard_note} = row) do
    d4h
    |> D4H.update_whiteboard_note(row.d4h_record_id, row.new_value)
    |> record_result(& &1.d4h_whiteboard_note_id)
  end

  defp write(d4h, %ChangeSetRow{action: :delete_whiteboard_note} = row),
    do: d4h |> D4H.delete_whiteboard_note(row.d4h_record_id) |> record_result(& &1)

  defp write(d4h, %ChangeSetRow{action: :create_location_bookmark, new_value: new_value}),
    do:
      d4h
      |> D4H.create_location_bookmark(new_value)
      |> record_result(& &1.d4h_location_bookmark_id)

  defp write(d4h, %ChangeSetRow{action: :update_location_bookmark} = row) do
    d4h
    |> D4H.update_location_bookmark(row.d4h_record_id, row.new_value)
    |> record_result(& &1.d4h_location_bookmark_id)
  end

  defp write(d4h, %ChangeSetRow{action: :delete_location_bookmark} = row),
    do: d4h |> D4H.delete_location_bookmark(row.d4h_record_id) |> record_result(& &1)

  defp write(d4h, %ChangeSetRow{action: :create_safety_report, new_value: new_value}),
    do:
      d4h
      |> D4H.create_safety_report(new_value)
      |> record_result(& &1.d4h_safety_report_id)

  defp write(d4h, %ChangeSetRow{action: :update_safety_report} = row) do
    d4h
    |> D4H.update_safety_report(row.d4h_record_id, Map.delete(row.new_value, "created_in_set"))
    |> record_result(fn _report -> row.d4h_record_id end)
  end

  defp write(d4h, %ChangeSetRow{action: action} = row)
       when action in [:approve_safety_report, :unapprove_safety_report] do
    d4h
    |> D4H.approve_safety_report(row.d4h_record_id, action == :approve_safety_report)
    |> record_result(fn _report -> row.d4h_record_id end)
  end

  # A field write keeps D4H's answer on the row, so the caller updates its copy from it.
  defp write(d4h, %ChangeSetRow{action: :create_custom_field, new_value: new_value}),
    do: d4h |> D4H.create_custom_field(new_value) |> answer_result(& &1.d4h_custom_field_id)

  defp write(d4h, %ChangeSetRow{action: :update_custom_field} = row) do
    d4h
    |> D4H.update_custom_field(row.d4h_record_id, row.new_value)
    |> answer_result(& &1.d4h_custom_field_id, row)
  end

  defp write(d4h, %ChangeSetRow{action: :delete_custom_field} = row),
    do: d4h |> D4H.delete_custom_field(row.d4h_record_id) |> record_result(& &1)

  defp write(d4h, %ChangeSetRow{action: :create_custom_field_option, new_value: new_value}) do
    d4h
    |> D4H.create_custom_field_option(new_value["d4h_custom_field_id"], new_value)
    |> answer_result(& &1["id"])
  end

  defp write(d4h, %ChangeSetRow{action: :update_custom_field_option} = row) do
    d4h
    |> D4H.update_custom_field_option(row.d4h_record_id, row.new_value)
    |> answer_result(& &1["id"], row)
  end

  defp write(d4h, %ChangeSetRow{action: :create_resource_bundle, new_value: new_value}) do
    d4h
    |> D4H.create_resource_bundle(new_value["target"], new_value["title"], new_value["ordering"])
    |> answer_result(& &1.d4h_bundle_id)
  end

  defp record_result({:ok, record}, id), do: {:applied, id.(record)}
  defp record_result({:error, error}, _id), do: {:failed, edit_failure_text(error), error}

  # Records refuses an edit with a title that says what is wrong, so that is the message.
  # Any other failure goes to failure_text/3.
  defp edit_failure_text(%D4H.Error{status: status, message: message})
       when status in 400..499,
       do: String.replace(message, ~r/ \(\d+\)$/, "")

  defp edit_failure_text(error), do: error

  # An answer the adapter can't build is nil: the write went, and the sync copies it.
  defp answer_result(result, id, row \\ %ChangeSetRow{})
  defp answer_result({:ok, nil}, _id, row), do: {:applied, row.d4h_record_id, nil}
  defp answer_result({:ok, record}, id, _row), do: {:applied, id.(record), record}
  defp answer_result(error, id, _row), do: record_result(error, id)

  defp photo_result({:ok, _record}, row), do: {:applied, row.d4h_record_id}
  defp photo_result({:error, error}, _row), do: {:failed, error}

  defp attendance_result({:ok, info}), do: {:applied, info.d4h_attendance_id}
  defp attendance_result({:error, error}), do: {:failed, error}

  # The row keeps the item's id, so the item's History finds it, and the caller gets the
  # document's.
  defp photo_document({:applied, %D4H.Document{} = document}, d4h_equipment_id),
    do: {:applied, d4h_equipment_id, document}

  defp photo_document(failed, _d4h_equipment_id), do: failed

  # A failed write names who refused or did not answer. D4H answers an attendance write
  # 400 or 404 when the activity or the row is gone, so that says so first.
  defp failure_text({:failed, text, error}, row, team) do
    {:failed, text} = failure_text({:failed, text}, row, team)
    {:failed, text, error}
  end

  defp failure_text({:failed, error}, row, team) when is_exception(error) do
    text = D4H.error_text(team, error)

    if row.action in [:create_attendance, :update_attendance, :delete_attendance] and
         match?(%D4H.Error{status: status} when status in [400, 404], error),
       do: {:failed, "The activity may have been deleted or changed. #{text}"},
       else: {:failed, text}
  end

  defp failure_text(result, _row, _team), do: result

  defp time(nil), do: nil

  defp time(iso) do
    {:ok, datetime, 0} = DateTime.from_iso8601(iso)
    datetime
  end

  @doc "A time for a row's `old_value` or `new_value`, which are stored as JSON."
  def iso(nil), do: nil
  def iso(%DateTime{} = datetime), do: DateTime.to_iso8601(datetime)
end
