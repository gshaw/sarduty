defmodule App.Operation.RefreshD4HData do
  import Ecto.Query

  alias App.Adapter.D4H
  alias App.Adapter.FileStore
  alias App.Model.Activity
  alias App.Model.Attendance
  alias App.Model.CustomField
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentUsage
  alias App.Model.Group
  alias App.Model.GroupMember
  alias App.Model.LocationBookmark
  alias App.Model.Member
  alias App.Model.MemberQualificationAward
  alias App.Model.OffCallTime
  alias App.Model.Qualification
  alias App.Model.SafetyReport
  alias App.Model.Tag
  alias App.Model.Team
  alias App.Model.WhiteboardNote
  alias App.Operation.CheckTeamKey
  alias App.Operation.RecordD4HChanges
  alias App.Operation.RefreshD4HData
  alias App.Operation.RefreshTeamDetails
  alias App.Operation.SyncD4HChanges
  alias App.Repo

  require Logger

  # A missing or rejected key needs a person to fix it, so it comes back as
  # `{:error, reason}` rather than an exception to retry and report.
  def call(%Team{d4h_access_key: key}) when key in [nil, ""], do: {:error, :no_key}

  def call(%Team{} = team) do
    team = team |> check_key() |> refresh_details()
    d4h = D4H.build_context_from_team(team)
    progress = RefreshD4HData.Progress.new(team.id)
    refresh(d4h, team, progress)
  rescue
    error in D4H.Error ->
      if error.status in [401, 403] do
        {:error, {:key_rejected, error.status}}
      else
        reraise error, __STACKTRACE__
      end
  end

  def error_message(_team, :no_key), do: "No access key. Save one in team settings."

  def error_message(team, {:key_rejected, status}),
    do:
      "#{D4H.service_name(team)} refused your access key (#{status}). Save a new one in team settings."

  # Who the key belongs to and what D4H lets it do, read again on every full refresh
  # (#727). A rejected key is left for the refresh's own requests to report.
  defp check_key(team) do
    case CheckTeamKey.call(team) do
      {:ok, team} -> team
      {:error, _reason} -> team
    end
  end

  # The team's place, time zone (#1076), and own field values (#1056), first, so the
  # stages after read days in the new zone. D4H moves no list head when the values
  # change, so the syncs never read them. A refusal keeps the ones it has.
  defp refresh_details(team) do
    case RefreshTeamDetails.call(team) do
      {:ok, team} ->
        team

      {:error, reason} ->
        Logger.warning("Team #{team.id}'s details weren't refreshed: #{inspect(reason)}")

        team
    end
  end

  @activity_types ["exercises", "events", "incidents"]

  defp refresh(d4h, team, progress) do
    started_at = DateTime.utc_now()
    # Seen before any stage, so the next sync fetches whatever changes while this runs.
    heads =
      SyncD4HChanges.fetch_heads(d4h,
        safety_reports?: team.safety_reports_enabled,
        on_call?: Team.on_call_in_d4h?(team)
      )

    before = count_rows(team.id)

    RecordD4HChanges.recording(team, started_at, fn ->
      progress = refresh_team_data(d4h, team, progress)
      progress = refresh_custom_fields(d4h, team, progress)
      {tag_index, progress} = refresh_members_and_tags(d4h, team, progress)
      progress = refresh_all_activities(d4h, team, tag_index, progress)
      progress = refresh_qualifications(d4h, team, progress)
      progress = refresh_groups(d4h, team, progress)
      progress = refresh_equipment(d4h, team, progress)
      progress = refresh_whiteboard(d4h, team, progress)
      progress = refresh_safety_reports(d4h, team, progress)
      progress = refresh_on_call(d4h, team, progress)
      progress = refresh_location_bookmarks(d4h, team, progress)
      RefreshD4HData.Progress.complete(progress)
    end)

    missed = count_corrections(team.id, started_at, before)
    team = team.id |> Team.get!() |> SyncD4HChanges.save_heads(heads, started_at)
    {:ok, update_team_refreshed_at(team), missed}
  end

  # If these stay at zero for a month, the refresh can run weekly (#163). A stage that
  # rewrites every row each night can only show what it added, so it counts by inserted_at.
  defp count_corrections(team_id, started_at, before) do
    tables = tables(team_id)

    missed =
      for {name, deleted, query, stamp} <- tables,
          written = query |> where([r], field(r, ^stamp) >= ^started_at),
          kept = query |> where([r], r.inserted_at < ^started_at),
          pair <- [
            {name, Repo.aggregate(written, :count)},
            {deleted, before[name] - Repo.aggregate(kept, :count)}
          ],
          into: %{},
          do: pair

    missed = Map.update!(missed, :activities_deleted, &(&1 + soft_deleted(team_id, started_at)))

    summary =
      Enum.map_join(tables, ", ", fn {name, deleted, _query, _stamp} ->
        "#{name} #{missed[name]} (#{missed[deleted]} deleted)"
      end)

    Logger.info("Full refresh of team #{team_id} changed rows the syncs missed: #{summary}")
    missed
  end

  # An activity D4H deleted keeps its row, marked, so it counts as written and deleted.
  defp soft_deleted(team_id, started_at) do
    since = DateTime.truncate(started_at, :second)

    Activity
    |> where([a], a.team_id == ^team_id and a.deleted_at >= ^since)
    |> Repo.aggregate(:count)
  end

  defp count_rows(team_id) do
    team_id
    |> tables()
    |> Map.new(fn {name, _deleted, query, _stamp} -> {name, Repo.aggregate(query, :count)} end)
  end

  defp tables(team_id) do
    member_ids = from(m in Member, where: m.team_id == ^team_id, select: m.id)
    attendance = where(Attendance, [a], a.member_id in subquery(member_ids))
    awards = where(MemberQualificationAward, [a], a.member_id in subquery(member_ids))
    group_members = where(GroupMember, [g], g.member_id in subquery(member_ids))

    [
      {:members, :members_deleted, where(Member, team_id: ^team_id), :updated_at},
      {:activities, :activities_deleted, where(Activity, team_id: ^team_id), :updated_at},
      {:attendance, :attendance_deleted, attendance, :updated_at},
      {:qualifications, :qualifications_deleted, where(Qualification, team_id: ^team_id),
       :updated_at},
      {:awards, :awards_deleted, awards, :updated_at},
      {:groups, :groups_deleted, where(Group, team_id: ^team_id), :updated_at},
      {:group_members, :group_members_deleted, group_members, :updated_at},
      {:equipment, :equipment_deleted, where(EquipmentItem, team_id: ^team_id), :updated_at},
      {:equipment_usages, :equipment_usages_deleted, where(EquipmentUsage, team_id: ^team_id),
       :updated_at},
      {:tags, :tags_deleted, where(Tag, team_id: ^team_id), :inserted_at},
      {:custom_fields, :custom_fields_deleted, where(CustomField, team_id: ^team_id),
       :inserted_at},
      {:safety_reports, :safety_reports_deleted, where(SafetyReport, team_id: ^team_id),
       :inserted_at},
      {:whiteboard_notes, :whiteboard_notes_deleted, where(WhiteboardNote, team_id: ^team_id),
       :inserted_at},
      {:off_call_times, :off_call_times_deleted, where(OffCallTime, team_id: ^team_id),
       :inserted_at},
      {:location_bookmarks, :location_bookmarks_deleted,
       where(LocationBookmark, team_id: ^team_id), :inserted_at}
    ]
  end

  defp refresh_team_data(d4h, team, progress) do
    progress = RefreshD4HData.Progress.update_stage(progress, "Team logo")
    save_team_logo(d4h, team)
    RefreshD4HData.Progress.finish_stage(progress)
  end

  defp refresh_custom_fields(d4h, team, progress) do
    progress = RefreshD4HData.Progress.update_stage(progress, "Custom fields")
    RefreshD4HData.UpsertCustomFields.call(d4h, team)
    RefreshD4HData.Progress.finish_stage(progress)
  end

  defp refresh_members_and_tags(d4h, team, progress) do
    progress = RefreshD4HData.Progress.update_stage(progress, "Members")
    {_count, progress} = RefreshD4HData.UpsertMembers.call(d4h, team, progress)
    progress = RefreshD4HData.Progress.finish_stage(progress)

    progress = RefreshD4HData.Progress.update_stage(progress, "Tags")
    tag_index = RefreshD4HData.UpsertTags.call(d4h, team)
    progress = RefreshD4HData.Progress.finish_stage(progress)

    {tag_index, progress}
  end

  defp refresh_all_activities(d4h, team, tag_index, progress) do
    Enum.reduce(@activity_types, progress, fn kind, prog ->
      refresh_activities_by_type(d4h, team, tag_index, kind, prog)
    end)
  end

  defp refresh_activities_by_type(d4h, team, tag_index, kind, progress) do
    progress = RefreshD4HData.Progress.update_stage(progress, String.capitalize(kind))

    {_count, progress} =
      RefreshD4HData.UpsertActivities.call(d4h, team, tag_index, kind, progress)

    RefreshD4HData.Progress.finish_stage(progress)
  end

  defp refresh_qualifications(d4h, team, progress) do
    progress = RefreshD4HData.Progress.update_stage(progress, "Attendances")
    {_count, progress} = RefreshD4HData.UpsertAttendances.call(d4h, team, progress)
    progress = RefreshD4HData.Progress.finish_stage(progress)

    progress = RefreshD4HData.Progress.update_stage(progress, "Qualifications")
    {_count, progress} = RefreshD4HData.UpsertQualifications.call(d4h, team, progress)
    progress = RefreshD4HData.Progress.finish_stage(progress)

    progress = RefreshD4HData.Progress.update_stage(progress, "Qualification awards")
    {_count, progress} = RefreshD4HData.UpsertQualificationAwards.call(d4h, team, progress)
    RefreshD4HData.UpsertAwardDocuments.call(d4h, team)
    RefreshD4HData.Progress.finish_stage(progress)
  end

  defp refresh_groups(d4h, team, progress) do
    progress = RefreshD4HData.Progress.update_stage(progress, "Groups")
    {_count, progress} = RefreshD4HData.UpsertGroups.call(d4h, team, progress)
    progress = RefreshD4HData.Progress.finish_stage(progress)

    progress = RefreshD4HData.Progress.update_stage(progress, "Group memberships")
    {_count, progress} = RefreshD4HData.UpsertGroupMemberships.call(d4h, team, progress)
    RefreshD4HData.Progress.finish_stage(progress)
  end

  defp refresh_equipment(d4h, team, progress) do
    progress = RefreshD4HData.Progress.update_stage(progress, "Equipment")
    {_count, progress} = RefreshD4HData.UpsertEquipmentItems.call(d4h, team, progress)
    progress = RefreshD4HData.Progress.finish_stage(progress)

    progress = RefreshD4HData.Progress.update_stage(progress, "Equipment usages")
    {_count, progress} = RefreshD4HData.UpsertEquipmentUsages.call(d4h, team, progress)
    RefreshD4HData.Progress.finish_stage(progress)
  end

  # Every night while the team has the whiteboard turned on, even while D4H has its
  # module off, so a team that turns the module on in D4H gets its notes the next night
  # (#515). A team that hasn't turned it on is never asked.
  defp refresh_whiteboard(_d4h, %Team{whiteboard_enabled: false}, progress), do: progress

  defp refresh_whiteboard(d4h, team, progress) do
    progress = RefreshD4HData.Progress.update_stage(progress, "Whiteboard")
    RefreshD4HData.UpsertWhiteboardNotes.call(d4h, team)
    RefreshD4HData.Progress.finish_stage(progress)
  end

  # Every night while the team has safety reports turned on, even while D4H has its
  # module off, so they come back the morning after it turns it on (#841).
  defp refresh_safety_reports(d4h, team, progress) do
    if team.safety_reports_enabled do
      progress = RefreshD4HData.Progress.update_stage(progress, "Safety reports")
      RefreshD4HData.UpsertSafetyReports.call(d4h, team)
      RefreshD4HData.Progress.finish_stage(progress)
    else
      progress
    end
  end

  # A team D4H gets a copy for has its whole list read even when the head hasn't moved: two
  # changes in one second can look like none to the syncs. Every other D4H team is asked
  # too, so SAR Duty knows who to send to (#1267). SAR Duty Records has no on call to ask
  # about.
  defp refresh_on_call(d4h, team, progress) do
    cond do
      Team.on_call_in_d4h?(team) ->
        progress = RefreshD4HData.Progress.update_stage(progress, "On call")
        RefreshD4HData.UpsertOffCallTimes.call(d4h, team)
        RefreshD4HData.Progress.finish_stage(progress)

      D4H.records?(team) ->
        progress

      true ->
        RefreshD4HData.UpsertOffCallTimes.ask(d4h, team)
        progress
    end
  end

  defp refresh_location_bookmarks(d4h, team, progress) do
    progress = RefreshD4HData.Progress.update_stage(progress, "Location bookmarks")
    RefreshD4HData.UpsertLocationBookmarks.call(d4h, team)
    RefreshD4HData.Progress.finish_stage(progress)
  end

  defp update_team_refreshed_at(team) do
    changeset = Team.build_changeset(team, %{d4h_refreshed_at: DateTime.utc_now()})
    Repo.update!(changeset)
  end

  defp save_team_logo(d4h, team) do
    case D4H.fetch_team_image(d4h) do
      {:error, response} -> raise D4H.Error, response
      image -> team |> save_logo(image, DateTime.utc_now()) |> log_logo_error(team)
    end
  end

  # The rest of the refresh goes on, and the next night's tries the logo again.
  defp log_logo_error({:ok, _team}, _team_before), do: :ok

  defp log_logo_error({:error, reason}, team),
    do: Logger.error("Team #{team.id}'s logo not saved: #{inspect(reason)}")

  @doc """
  Saves the team's logo to the file store from D4H's answer, `{:ok, bytes, filename}` or
  `:none`. `{:ok, team}`, or `{:error, reason}` when the store can't answer, with the
  team as it was. Moves `logo_at` only when the saved bytes change, so the logo's URL
  stays put until then.
  """
  def save_logo(%Team{} = team, {:ok, bytes, _filename}, now) do
    case team |> Team.logo_key() |> FileStore.get() do
      {:ok, ^bytes} when team.logo_at != nil -> {:ok, team}
      {:error, reason} when reason != :not_found -> {:error, reason}
      _missing_or_old -> put_logo(team, bytes, now)
    end
  end

  def save_logo(%Team{logo_at: nil} = team, :none, _now), do: {:ok, team}

  # The team removed its image in D4H, so drop the one saved before. Deleted here, not
  # with FileStore.delete_later/1: the team's next logo has the same key.
  def save_logo(%Team{} = team, :none, _now) do
    with :ok <- team |> Team.logo_key() |> FileStore.delete(),
         do: {:ok, Team.put_logo_at!(team, nil)}
  end

  defp put_logo(team, bytes, now) do
    with :ok <- team |> Team.logo_key() |> FileStore.put(bytes),
         do: {:ok, Team.put_logo_at!(team, now)}
  end
end
