defmodule App.Operation.SyncD4HChanges do
  @moduledoc """
  Copies what changed in D4H since the last look, every 10 minutes (#163). The nightly
  full refresh, App.Operation.RefreshD4HData, stays as the safety net.

  One request per list, sorted by `updatedAt`, gives each list's total and newest
  change. When none moved, that's all. Otherwise small lists are fetched whole through
  the refresh's own stages, activities and attendance changed since the last look are
  fetched by date, and each touched activity's attendance is compared whole to catch
  deletes. When the attendance totals still differ, counts by year and then by month
  find one window to fetch again. plan/2 and windows_to_check/2 decide; call/2 fetches
  and writes.

  Every sync also reads the open years' activities whole (Service.Period), even when no
  head moved: D4H doesn't change an activity's `updatedAt` when its tags change, and
  letters and "Needs attention" read those tags.

  The whiteboard (#515) is the 14th list. A team with its module off answers 403, which
  reads as an empty list here, never as a rejected key. While the team's whiteboard is
  off, the sync skips it and the nightly refresh tries again. Location bookmarks (#614)
  are the 15th, and custom fields (#681) the 16th: their definitions only, since the
  values ride on the activities and equipment. SAR Duty Records serves them as D4H does.

  Safety reports (#841) are the 17th, asked only for a team with them turned on and
  D4H answering for them, so never of SAR Duty Records, which has none. A 403 is a head
  of its own, total -1, so a module turned off moves the head even on a team with no
  reports. A head that moved runs the copy, which notes D4H's no. A team whose last
  answer was no isn't asked again until the night's refresh.

  Off call times (#1267) are the 18th, `duties`, asked only while D4H gets a copy of the
  team's. A 403 is a head of its own as for safety reports, one for the module off and
  another for a key without the right. The head has no date filter, though the read takes
  only what hasn't ended: a time that ends would move a filtered total, and one added or
  deleted moves this one. They go both ways, so after the lists every sync compares each
  member's with D4H's, read again only when the head moved. That sends what a save could
  not, and keeps weekly times 2 weeks ahead (App.Operation.MatchOffCall).
  """

  import Ecto.Query

  alias App.Adapter.D4H
  alias App.Model.Activity
  alias App.Model.Attendance
  alias App.Model.Member
  alias App.Model.Tag
  alias App.Model.Team
  alias App.Operation.MatchOffCall
  alias App.Operation.RecordD4HChanges
  alias App.Operation.RefreshD4HData.Progress
  alias App.Operation.RefreshD4HData.UpsertActivities
  alias App.Operation.RefreshD4HData.UpsertAttendances
  alias App.Operation.RefreshD4HData.UpsertAwardDocuments
  alias App.Operation.RefreshD4HData.UpsertCustomFields
  alias App.Operation.RefreshD4HData.UpsertEquipmentItems
  alias App.Operation.RefreshD4HData.UpsertEquipmentUsages
  alias App.Operation.RefreshD4HData.UpsertGroupMemberships
  alias App.Operation.RefreshD4HData.UpsertGroups
  alias App.Operation.RefreshD4HData.UpsertLocationBookmarks
  alias App.Operation.RefreshD4HData.UpsertMembers
  alias App.Operation.RefreshD4HData.UpsertOffCallTimes
  alias App.Operation.RefreshD4HData.UpsertQualificationAwards
  alias App.Operation.RefreshD4HData.UpsertQualifications
  alias App.Operation.RefreshD4HData.UpsertSafetyReports
  alias App.Operation.RefreshD4HData.UpsertTags
  alias App.Operation.RefreshD4HData.UpsertWhiteboardNotes
  alias App.Repo

  require Logger

  @lists ~w(members tags exercises events incidents attendance member-qualifications
            member-qualification-awards award-documents member-groups
            member-group-memberships equipment equipment-usages whiteboard
            location-bookmarks custom-fields health-safety-reports duties)

  @doc "Every D4H list the sync copies, by name: what a full refresh changes."
  def lists, do: @lists

  # A D4H team may not have the equipment module (#271).
  @equipment_lists ~w(equipment equipment-usages)

  @activity_kinds ~w(exercises events incidents)
  @activity_kind %{"exercises" => "exercise", "events" => "event", "incidents" => "incident"}

  # Fetched whole when they change, in this order, since later ones point at earlier ones.
  # Equipment usages and safety reports come after activities, in apply_plan/5, so a new
  # activity's usages and reports find it.
  @small_lists ~w(custom-fields members member-qualifications member-qualification-awards award-documents
                  member-groups member-group-memberships equipment equipment-usages
                  whiteboard location-bookmarks health-safety-reports)

  @after_activities ~w(equipment-usages health-safety-reports)

  # Rows that were skipped for an unknown parent come in once the parent does.
  @dependents %{
    "members" => [
      "member-qualification-awards",
      "award-documents",
      "member-group-memberships",
      "duties"
    ],
    "member-qualifications" => ["member-qualification-awards", "award-documents"],
    "member-qualification-awards" => ["award-documents"],
    "member-groups" => ["member-group-memberships"],
    "equipment" => ["equipment-usages"]
  }

  # The cursor is the newest change D4H showed last time, less this overlap, so our
  # clock never matters and a row updated mid-sync is seen again.
  @overlap_seconds 5 * 60
  @start_of_time ~U[2000-01-01 00:00:00Z]
  @concurrency 4

  @doc """
  What to fetch, from the list heads the last sync saw and the ones D4H shows now. A
  head is `%{total_size: n, newest_updated_at: datetime}`.

  `:seed` when there is no previous look, `:unchanged` when no head moved. Otherwise a
  map: `lists` to fetch whole, in order; `duties?`, whether to read the off call times;
  `activities`, by kind, with the `updated_after`
  cursor, whether to compare every id to find deletes (when the kind's own head moved),
  and whether its rows count as touched; and `attendance_since`, nil when attendance didn't
  move. A tag change refetches every activity, since activities store tag titles; those
  don't count as touched, or every activity's attendance would be fetched.
  """
  def plan(nil, _heads), do: :seed

  def plan(previous, heads) do
    case Enum.filter(@lists, &moved?(Map.get(previous, &1), Map.get(heads, &1))) do
      [] -> :unchanged
      changed -> plan_changed(previous, changed)
    end
  end

  defp plan_changed(previous, changed) do
    refetch = Enum.flat_map(changed, &[&1 | Map.get(@dependents, &1, [])])
    refetch_all? = "tags" in changed

    activities =
      for kind <- @activity_kinds, refetch_all? or kind in changed, into: %{} do
        since = since(previous[kind])

        {kind,
         %{
           updated_after: if(refetch_all?, do: @start_of_time, else: since),
           compare_ids?: kind in changed,
           touch?: not refetch_all?
         }}
      end

    %{
      changed: changed,
      lists: Enum.filter(@small_lists, &(&1 in refetch)),
      duties?: "duties" in refetch,
      activities: activities,
      attendance_since: if("attendance" in changed, do: since(previous["attendance"]))
    }
  end

  # Heads saved before they kept fractions of a second compare to the second, so the
  # first sync after that change doesn't refetch every list.
  defp moved?(
         %{newest_updated_at: %DateTime{microsecond: {0, 0}} = at} = previous,
         %{newest_updated_at: %DateTime{} = now} = head
       ),
       do:
         previous.total_size != head.total_size or
           DateTime.compare(at, DateTime.truncate(now, :second)) != :eq

  defp moved?(previous, head), do: previous != head

  defp since(%{newest_updated_at: %DateTime{} = at}), do: DateTime.add(at, -@overlap_seconds)
  defp since(_never_or_empty), do: @start_of_time

  @doc """
  The windows whose counts differ, in the order given. `windows` is a list of
  `{starts_after, starts_before}`; the counts are maps keyed by window.
  """
  def windows_to_check(windows, local_counts, d4h_counts) do
    Enum.filter(windows, &(Map.get(local_counts, &1, 0) != Map.get(d4h_counts, &1, 0)))
  end

  @doc "A window per year, `[Jan 1, next Jan 1)`, in UTC."
  def year_windows(first_year, last_year) do
    for year <- first_year..last_year//1, do: {start_of(year, 1), start_of(year + 1, 1)}
  end

  @doc "A window per month of the year that `year_window` starts."
  def month_windows({%DateTime{year: year}, _starts_before}) do
    for month <- 1..12 do
      {next_year, next_month} = if month == 12, do: {year + 1, 1}, else: {year, month + 1}
      {start_of(year, month), start_of(next_year, next_month)}
    end
  end

  defp start_of(year, month),
    do: year |> Date.new!(month, 1) |> DateTime.new!(~T[00:00:00], "Etc/UTC")

  # A missing or rejected key needs a person, so it comes back as `{:error, reason}`, as
  # in the full refresh, which reports it on the dashboards.
  @doc """
  Fetches and saves what changed. `{:ok, team, changed}`, where `changed` lists the D4H
  lists that moved, empty when nothing did.
  """
  def call(team, now \\ DateTime.utc_now())

  def call(%Team{d4h_access_key: key}, _now) when key in [nil, ""], do: {:error, :no_key}

  def call(%Team{} = team, now) do
    d4h = D4H.build_context_from_team(team)

    heads =
      fetch_heads(d4h,
        whiteboard?: Team.whiteboard?(team),
        safety_reports?: asks_for_safety_reports?(team),
        on_call?: Team.on_call_in_d4h?(team)
      )

    changed =
      case plan(previous_heads(team), heads) do
        :seed ->
          []

        plan ->
          changed =
            RecordD4HChanges.recording(team, now, fn -> sync(d4h, team, plan, heads, now) end)

          match_off_call(d4h, team, plan, heads, now)
          changed
      end

    {:ok, save_heads(team, heads, now), changed}
  rescue
    error in D4H.Error ->
      if error.status in [401, 403],
        do: {:error, {:key_rejected, error.status}},
        else: reraise(error, __STACKTRACE__)
  end

  @empty_head %{total_size: 0, newest_updated_at: nil}

  # D4H's 403 for safety reports or off call times, which no list's total can be.
  @module_off_head %{total_size: -1, newest_updated_at: nil}

  # A key that can't read off call times, so the module going off after it is a move.
  @refused_head %{total_size: -2, newest_updated_at: nil}

  @doc """
  Every list's head, 4 requests at a time. A D4H team without equipment gets empty
  equipment lists, and one with the whiteboard off an empty whiteboard. With
  `whiteboard?: false` the whiteboard isn't asked. Safety reports are asked only with
  `safety_reports?: true`, and off call times with `on_call?: true`, and otherwise have no
  head.
  """
  def fetch_heads(d4h, opts \\ []) do
    whiteboard? = Keyword.get(opts, :whiteboard?, true)
    safety_reports? = Keyword.get(opts, :safety_reports?, false)
    on_call? = Keyword.get(opts, :on_call?, false)
    asked? = %{"health-safety-reports" => safety_reports?, "duties" => on_call?}

    @lists
    |> Enum.filter(&Map.get(asked?, &1, true))
    |> parallel(fn
      "whiteboard" when not whiteboard? -> {"whiteboard", @empty_head}
      list -> {list, fetch_head(d4h, list)}
    end)
    |> Map.new()
  end

  defp fetch_head(d4h, list) when list in @equipment_lists do
    case UpsertEquipmentItems.no_equipment(fn -> D4H.fetch_list_head(d4h, "/" <> list) end) do
      {:ok, head} -> head
      :none -> @empty_head
    end
  end

  defp fetch_head(d4h, "whiteboard") do
    D4H.fetch_list_head(d4h, "/whiteboard")
  rescue
    error in D4H.Error ->
      if error.status == 403, do: @empty_head, else: reraise(error, __STACKTRACE__)
  end

  defp fetch_head(d4h, "duties") do
    case D4H.fetch_duties_head(d4h) do
      {:ok, head} -> head
      :off -> @module_off_head
      {:refused, _error} -> @refused_head
    end
  end

  defp fetch_head(d4h, "health-safety-reports") do
    D4H.fetch_list_head(d4h, "/health-safety-reports")
  rescue
    error in D4H.Error ->
      if error.status == 403, do: @module_off_head, else: reraise(error, __STACKTRACE__)
  end

  # Award certificates (#314) are the documents list, filtered.
  defp fetch_head(d4h, "award-documents"),
    do: D4H.fetch_list_head(d4h, "/documents", D4H.award_documents_params())

  defp fetch_head(d4h, "location-bookmarks"),
    do: D4H.fetch_list_head(d4h, "/location-bookmarks", D4H.location_bookmark_params())

  defp fetch_head(d4h, list), do: D4H.fetch_list_head(d4h, "/" <> list)

  @doc """
  Records the heads as what this team's copy now matches, and clears any failure. The
  full refresh calls this too, with the heads it saw before it started.
  """
  def save_heads(team, heads, now) do
    encoded =
      Map.new(heads, fn {list, head} ->
        {list,
         %{
           "total_size" => head.total_size,
           "newest_updated_at" =>
             head.newest_updated_at && DateTime.to_iso8601(head.newest_updated_at)
         }}
      end)

    {:ok, team} = Team.update(team, %{d4h_synced_at: now, d4h_sync_state: %{"heads" => encoded}})
    team
  end

  @doc "The heads the last sync or refresh saw, or nil."
  def previous_heads(%Team{d4h_sync_state: %{"heads" => heads}}) when is_map(heads) do
    Map.new(heads, fn {list, head} ->
      {list,
       %{
         total_size: head["total_size"],
         newest_updated_at: head["newest_updated_at"] && parse(head["newest_updated_at"])
       }}
    end)
  end

  def previous_heads(%Team{}), do: nil

  defp parse(iso) do
    {:ok, at, 0} = DateTime.from_iso8601(iso)
    at
  end

  @doc """
  Notes that D4H rejected the team key, which stops the syncs until a new key is saved
  (`forget_key_rejected/1`) or a refresh gets far enough to save its heads.
  """
  def record_key_rejected(%Team{} = team) do
    state = Map.put(team.d4h_sync_state || %{}, "key_rejected", true)
    {:ok, team} = Team.update(team, %{d4h_sync_state: state})
    team
  end

  def key_rejected?(%Team{d4h_sync_state: %{"key_rejected" => true}}), do: true
  def key_rejected?(%Team{}), do: false

  @doc "The sync state without the rejected key mark, for when a new key is saved."
  def forget_key_rejected(state), do: Map.delete(state || %{}, "key_rejected")

  @doc """
  Notes a failed sync. Returns the team and whether to tell Honeybadger: only once, after
  an hour of failures, since the next sync is 10 minutes away and usually works.
  """
  def record_failure(%Team{} = team, now) do
    state = team.d4h_sync_state || %{}
    failing_since = (state["failing_since"] && parse(state["failing_since"])) || now
    report? = state["reported"] != true and DateTime.diff(now, failing_since) >= 3600

    state =
      Map.merge(state, %{
        "failing_since" => DateTime.to_iso8601(failing_since),
        "reported" => state["reported"] == true or report?
      })

    {:ok, team} = Team.update(team, %{d4h_sync_state: state})
    {team, report?}
  end

  defp apply_plan(d4h, team, plan, heads, now) do
    progress = Progress.quiet(team.id)
    {late, early} = Enum.split_with(plan.lists, &(&1 in @after_activities))
    Enum.each(early, &fetch_list(&1, d4h, team, progress))

    touched =
      d4h
      |> sync_activities(team, plan.activities, now)
      |> MapSet.union(sync_attendance(d4h, team, plan.attendance_since))

    Enum.each(late, &fetch_list(&1, d4h, team, progress))

    sync_touched_attendance(d4h, team, touched)

    if plan.attendance_since,
      do: check_attendance_counts(d4h, team, heads["attendance"].total_size, now)

    Logger.info("Synced #{Enum.join(plan.changed, ", ")} for team #{team.id}")
    plan.changed
  end

  # Last, and with no head moved too. When one of its writes to D4H fails the next sync
  # sends it, but when D4H can't be read this raises, so the head is still a moved one.
  defp match_off_call(d4h, team, plan, heads, now) do
    cond do
      not Team.on_call_in_d4h?(team) -> :ok
      is_map(plan) and plan.duties? -> UpsertOffCallTimes.call(d4h, team, now)
      heads["duties"] in [@module_off_head, @refused_head] -> :ok
      true -> MatchOffCall.all(team, nil, now)
    end
  end

  # The names of the lists that changed.
  defp sync(d4h, team, plan, heads, now) do
    planned = if is_map(plan), do: apply_plan(d4h, team, plan, heads, now), else: []
    Enum.uniq(planned ++ sync_open_years(d4h, team, now))
  end

  # The open years' activities, compared whole: 1 page per kind for most teams. Tag titles
  # come from the local copy, which the plan refreshed first if D4H's tags moved.
  defp sync_open_years(d4h, team, now) do
    starts_after = Service.Period.open_years_start(now, team.timezone)
    tag_index = local_tag_index(team)

    changed? =
      Enum.reduce(@activity_kinds, false, fn kind, changed? ->
        D4H.reduce_activities_starting_after(
          d4h,
          tag_index,
          kind,
          starts_after,
          changed?,
          &upsert_rows(team, &1, &2)
        )
      end)

    if changed?, do: ["open-year activities"], else: []
  end

  defp local_tag_index(team) do
    Tag
    |> where(team_id: ^team.id)
    |> select([t], {t.d4h_tag_id, t.title})
    |> Repo.all()
    |> Map.new()
  end

  defp upsert_rows(team, rows, changed?),
    do: Enum.reduce(rows, changed?, &(UpsertActivities.upsert(team.id, &1) == :changed or &2))

  defp fetch_list("custom-fields", d4h, team, _progress), do: UpsertCustomFields.call(d4h, team)

  defp fetch_list("members", d4h, team, progress), do: UpsertMembers.call(d4h, team, progress)

  defp fetch_list("member-qualifications", d4h, team, progress),
    do: UpsertQualifications.call(d4h, team, progress)

  defp fetch_list("member-qualification-awards", d4h, team, progress),
    do: UpsertQualificationAwards.call(d4h, team, progress)

  defp fetch_list("award-documents", d4h, team, _progress),
    do: UpsertAwardDocuments.call(d4h, team)

  defp fetch_list("member-groups", d4h, team, progress),
    do: UpsertGroups.call(d4h, team, progress)

  defp fetch_list("member-group-memberships", d4h, team, progress),
    do: UpsertGroupMemberships.call(d4h, team, progress)

  defp fetch_list("equipment", d4h, team, progress),
    do: UpsertEquipmentItems.call(d4h, team, progress)

  defp fetch_list("equipment-usages", d4h, team, progress),
    do: UpsertEquipmentUsages.call(d4h, team, progress)

  # A head that moved only because the team turned the whiteboard off reads nothing.
  defp fetch_list("whiteboard", d4h, team, _progress),
    do: if(Team.whiteboard?(team), do: UpsertWhiteboardNotes.call(d4h, team))

  # A head that moved only because the team turned safety reports off, or because D4H
  # said no last time, reads nothing.
  defp fetch_list("health-safety-reports", d4h, team, _progress),
    do: if(asks_for_safety_reports?(team), do: UpsertSafetyReports.call(d4h, team))

  defp fetch_list("location-bookmarks", d4h, team, _progress),
    do: UpsertLocationBookmarks.call(d4h, team)

  defp asks_for_safety_reports?(team), do: Team.safety_reports?(team)

  # D4H ids of the activities saved or marked deleted whose attendance is worth checking.
  defp sync_activities(_d4h, _team, activities, _now) when activities == %{}, do: MapSet.new()

  defp sync_activities(d4h, team, activities, now) do
    tag_index = UpsertTags.call(d4h, team)

    Enum.reduce(activities, MapSet.new(), fn {kind, cursors}, touched ->
      d4h
      |> sync_activity_kind(team, tag_index, kind, cursors, now)
      |> Enum.into(touched)
    end)
  end

  defp sync_activity_kind(d4h, team, tag_index, kind, cursors, now) do
    listed =
      D4H.reduce_activities_updated_after(d4h, tag_index, kind, cursors.updated_after, [], fn
        rows, acc ->
          Enum.each(rows, &UpsertActivities.upsert(team.id, &1))
          acc ++ Enum.map(rows, & &1.d4h_activity_id)
      end)

    UpsertActivities.clear_deleted(team, listed)
    deleted = if cursors.compare_ids?, do: mark_deleted(d4h, team, kind, now), else: []
    if cursors.touch?, do: listed ++ deleted, else: deleted
  end

  # D4H leaves deleted activities out of its lists, so compare every id it lists with
  # this copy, as the full refresh does. One or two pages per kind. Returns the D4H ids
  # newly marked deleted, so their attendance is checked too.
  defp mark_deleted(d4h, team, kind, now) do
    listed_ids = d4h |> D4H.fetch_activity_ids(kind) |> MapSet.new()
    plan = UpsertActivities.mark_deleted(team, Map.fetch!(@activity_kind, kind), listed_ids, now)

    Activity
    |> where([a], a.team_id == ^team.id and a.id in ^plan.delete)
    |> select([a], a.d4h_activity_id)
    |> Repo.all()
  end

  defp sync_attendance(_d4h, _team, nil), do: MapSet.new()

  defp sync_attendance(d4h, team, since) do
    rows = D4H.fetch_attendances_changed_since(d4h, since)
    context = UpsertAttendances.build_context(team.id)
    Enum.each(rows, &UpsertAttendances.upsert(context, &1))
    MapSet.new(rows, & &1.d4h_activity_id)
  end

  # A deleted attendance row leaves no trace in D4H, so fetch each touched activity's
  # rows whole and drop the local ones D4H didn't return.
  defp sync_touched_attendance(d4h, team, touched) do
    touched = MapSet.to_list(touched)

    activities =
      Activity
      |> where([a], a.team_id == ^team.id and a.d4h_activity_id in ^touched)
      |> select([a], {a.id, a.d4h_activity_id})
      |> Repo.all()

    fetched = parallel(activities, &fetch_activity_attendance(d4h, &1))
    context = UpsertAttendances.build_context(team.id)

    for {activity_id, rows} <- fetched do
      Enum.each(rows, &UpsertAttendances.upsert(context, &1))
      synced = MapSet.new(rows, & &1.d4h_attendance_id)
      UpsertAttendances.delete_stale_for_activity(team.id, activity_id, synced)
    end
  end

  defp fetch_activity_attendance(d4h, {id, d4h_id}) do
    case D4H.fetch_attendance_infos(d4h, d4h_id) do
      {:ok, rows} -> {id, rows}
      {:error, error} -> raise error
    end
  end

  # Finds deletes on activities nothing else touched. Off by rows D4H has but this copy
  # skips (an unknown member or activity), the counts never match, so this refetches at
  # most one month per sync and logs it.
  defp check_attendance_counts(d4h, team, d4h_total, now) do
    local_total = team.id |> team_attendances() |> Repo.aggregate(:count)

    if local_total != d4h_total do
      years = year_windows(first_year(team.id, now), now.year + 1)

      with [year | _] <- differing_windows(d4h, team, years),
           [month | _] <- differing_windows(d4h, team, month_windows(year)) do
        refetch_window(d4h, team, month)
      else
        [] ->
          Logger.info(
            "Attendance counts differ for team #{team.id} (#{local_total} here, " <>
              "#{d4h_total} there), but no year or month does"
          )
      end
    end
  end

  defp differing_windows(d4h, team, windows) do
    local = Map.new(windows, &{&1, local_count(team.id, &1)})

    d4h_counts =
      windows
      |> parallel(fn {from, to} = window ->
        {window, D4H.fetch_attendance_count(d4h, from, to)}
      end)
      |> Map.new()

    windows_to_check(windows, local, d4h_counts)
  end

  defp refetch_window(d4h, team, {from, to}) do
    context = UpsertAttendances.build_context(team.id)

    synced =
      D4H.reduce_attendances_between(d4h, from, to, MapSet.new(), fn rows, acc ->
        Enum.each(rows, &UpsertAttendances.upsert(context, &1))
        Enum.into(rows, acc, & &1.d4h_attendance_id)
      end)

    deleted = UpsertAttendances.delete_stale_between(team.id, from, to, synced)

    Logger.info(
      "Refetched attendance for team #{team.id} from #{Date.to_iso8601(from)}: " <>
        "#{MapSet.size(synced)} rows, #{deleted} deleted"
    )
  end

  defp first_year(team_id, now) do
    case team_id |> team_attendances() |> select([a], min(a.started_at)) |> Repo.one() do
      %DateTime{year: year} -> year
      nil -> now.year
    end
  end

  defp local_count(team_id, {from, to}) do
    team_id
    |> team_attendances()
    |> where([a], a.started_at >= ^from and a.started_at < ^to)
    |> Repo.aggregate(:count)
  end

  defp team_attendances(team_id) do
    team_member_ids = from(m in Member, where: m.team_id == ^team_id, select: m.id)
    where(Attendance, [a], a.member_id in subquery(team_member_ids))
  end

  # Runs `fun` 4 at a time and returns the results in order. An error in one comes back
  # here as itself, so the D4H.Error rescue in call/2 still sees it.
  defp parallel(enum, fun) do
    enum
    |> Task.async_stream(
      fn item ->
        try do
          {:ok, fun.(item)}
        rescue
          error -> {:error, error, __STACKTRACE__}
        end
      end,
      max_concurrency: @concurrency,
      timeout: :timer.minutes(2)
    )
    |> Enum.map(fn
      {:ok, {:ok, result}} -> result
      {:ok, {:error, error, stacktrace}} -> reraise error, stacktrace
    end)
  end
end
