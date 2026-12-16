defmodule App.Operation.DeleteTeam do
  @moduledoc """
  The one place a team's rows are deleted. A SAR Duty admin's Delete team (`call/3`)
  uses it now; Try a demo (#857) and a team closing its own account call `purge/2` too.

  Every table with a `team_id` is in @team_tables, and every table whose rows hang off
  one of those without a `team_id` of its own is in @child_tables. DeleteTeamTest fails
  when a migration adds a table to neither, so a new table can't leave rows behind. It
  runs in one transaction with foreign keys checked at commit, so a row missed still
  rolls the whole delete back.

  Users stay: a user is only an email and may be on another team (#890 prunes logins
  that reach no team). Nothing in D4H changes. A team on SAR Duty Records goes from
  Records too: Records switches it off at once and deletes it 7 days on, so a Records
  admin can switch it back on until then (App.Adapter.D4H.delete_records_team/1).

  `snapshot: true` first copies the team's rows to a schema of their own in the same
  database, so App.Operation.RestoreTeam can undo a mistake for 7 days. It has every
  table, and in them only this team's rows (`write_copy/2`). The team's files in the store stay as
  long as the copy does, so a restored team has them. App.Worker.PruneEventsWorker
  deletes older copies, and their teams' files with them (`prune_snapshots/1`).
  """

  alias App.Accounts.User
  alias App.Adapter.D4H
  alias App.Adapter.FileStore
  alias App.Model.Event
  alias App.Model.Team
  alias App.Repo
  alias App.Worker.NotifyTeamDeletedWorker

  require Logger

  @snapshot_days 7

  @team_tables ~w(activities activity_updates ai_asks ai_drafts attendance_scans
                  attention_snoozes certificates change_set_rows check_answers checklist_items
                  checklists checks change_sets chore_categories
                  chore_events chores custom_fields custom_field_bundles d4h_changes d4h_file_copies demo_teams
                  endorsements equipment_batches equipment_batch_flags
                  equipment_batch_items equipment_batch_members equipment_batch_photos
                  equipment_batch_positions equipment_batch_setups
                  equipment_brands equipment_items equipment_labels
                  equipment_label_runs equipment_problems equipment_kinds
                  equipment_models equipment_places equipment_retired_reasons
                  equipment_usages events forms group_membership_changes group_rules groups
                  home_coordinates location_bookmarks member_away_periods member_cards
                  member_check_ins member_photos member_standing_changes members no_shows outbox_messages photo_asks qualifications
                  record_files reminders reports route_distances published_pdfs form_answers safety_reports
                  safety_report_categories safety_report_severities sign_requests tags
                  team_notification_members team_notifications templates trips
                  whiteboard_notes)

  @timeout :timer.minutes(2)

  # Table, its key, and the team table that key points at.
  @child_tables [
    {"attendances", "activity_id", "activities"},
    {"attendances", "member_id", "members"},
    {"group_members", "group_id", "groups"},
    {"group_members", "member_id", "members"},
    {"member_qualification_awards", "member_id", "members"},
    {"member_qualification_awards", "qualification_id", "qualifications"},
    {"published_pdf_files", "published_pdf_id", "published_pdfs"},
    {"form_pages", "form_id", "forms"},
    {"endorsement_includes", "endorsement_id", "endorsements"},
    {"endorsement_includes", "included_endorsement_id", "endorsements"},
    {"endorsement_qualifications", "endorsement_id", "endorsements"},
    {"group_rule_references", "endorsement_id", "endorsements"},
    {"group_rule_references", "group_rule_id", "group_rules"},
    {"chore_category_tags", "chore_category_id", "chore_categories"},
    {"chore_category_tags", "tag_id", "tags"},
    {"template_groups", "group_id", "groups"},
    {"template_groups", "template_id", "templates"},
    {"template_items", "equipment_item_id", "equipment_items"},
    {"template_items", "template_id", "templates"},
    {"template_tags", "tag_id", "tags"},
    {"template_tags", "template_id", "templates"},
    {"certificate_files", "certificate_id", "certificates"},
    {"safety_report_files", "safety_report_id", "safety_reports"},
    {"pass_registrations", "member_card_id", "member_cards"},
    {"report_versions", "report_id", "reports"},
    {"outbox_attachments", "outbox_message_id", "outbox_messages"}
  ]

  @doc false
  def team_tables, do: @team_tables

  @doc false
  def child_tables, do: @child_tables

  def snapshot_days, do: @snapshot_days

  @doc """
  A SAR Duty admin's delete: when `typed` matches the team's name, deletes it with a
  snapshot and emails every SAR Duty admin. `{:ok, result}` as `purge/2` gives it,
  `{:error, :name_mismatch}`, or `purge/2`'s error with nothing deleted.
  """
  def call(%Team{} = team, typed, %User{is_admin: true} = admin) do
    if Team.name_matches?(team, typed) do
      with {:ok, %{snapshot: snapshot}} = result <-
             purge(team, reason: :admin, by: admin, snapshot: true) do
        NotifyTeamDeletedWorker.enqueue(team, admin, snapshot)
        result
      end
    else
      {:error, :name_mismatch}
    end
  end

  @doc """
  Deletes the team and every row SAR Duty holds for it, cancels its waiting jobs, and
  records a `team_deleted` event (`demo_deleted` for a Try a demo team, #857, kept 90
  days, since there are many and they hold nothing real), in one transaction; then
  removes its files in the store, its logo with them (docs/files.md), when no snapshot
  can put the team back. A team on SAR Duty Records is deleted there first, after the snapshot,
  so a refusal deletes nothing.

  - `reason:` why, kept in the event: `:admin`, or `:demo`
  - `by:` the user who deleted it, or nil
  - `snapshot:` true copies the team's rows first

  Returns `{:ok, %{rows: count, snapshot: schema_or_nil}}`, or `{:error, %D4H.Error{}}`
  when Records refused. Each caller tells its own people.
  """
  def purge(%Team{} = team, opts) do
    snapshot = if Keyword.get(opts, :snapshot, false), do: take_snapshot(team)

    case delete_in_records(team) do
      :ok ->
        delete(team, snapshot, opts)

      {:error, _error} = error ->
        if snapshot, do: drop_copy(snapshot)
        error
    end
  end

  defp delete_in_records(team),
    do: if(D4H.records?(team), do: D4H.delete_records_team(team), else: :ok)

  @doc "How long deleting, copying, or restoring a whole team may take, over 80 tables."
  def timeout, do: @timeout

  defp delete(team, snapshot, opts) do
    reason = Keyword.fetch!(opts, :reason)
    by = Keyword.get(opts, :by)
    rows = team |> row_counts() |> Map.values() |> Enum.sum()

    # A table missing from the lists fails the commit, and nothing is deleted.
    {:ok, _event} =
      Repo.transaction(
        fn ->
          delete_rows(team)
          cancel_jobs(team)

          Event.record!(event_kind(reason),
            user_id: by && by.id,
            data: %{
              reason: reason,
              team_id: team.id,
              d4h_team_id: team.d4h_team_id,
              subdomain: team.subdomain,
              records: D4H.records?(team),
              rows: rows
            }
          )
        end,
        timeout: @timeout
      )

    if snapshot == nil, do: remove_files(team.id)
    Logger.info("Deleted team #{team.id} (#{team.subdomain}), #{reason}; snapshot #{snapshot}")
    {:ok, %{rows: rows, snapshot: snapshot}}
  end

  defp event_kind(:demo), do: :demo_deleted
  defp event_kind(_reason), do: :team_deleted

  @doc "Rows that go with the team, per table, leaving out tables with none."
  def row_counts(%Team{id: team_id}) do
    for {table, where} <- scopes(team_id), into: %{} do
      %{rows: [[count]]} = Repo.query!(~s|SELECT count(*) FROM "#{table}" WHERE #{where}|)
      {table, count}
    end
    |> Map.reject(fn {_table, count} -> count == 0 end)
  end

  @doc """
  Each table that holds the team's rows, with the WHERE that finds them: child tables
  first, so their WHERE still finds the parents, then team tables, and `teams` last.
  The WHERE reads parents in `schema`: the app's own, or a copy's for
  App.Operation.RestoreTeam.
  """
  def scopes(team_id, schema \\ "public") when is_integer(team_id) do
    children =
      @child_tables
      |> Enum.group_by(&elem(&1, 0), fn {_table, key, parent} ->
        ~s|"#{key}" IN (SELECT id FROM "#{schema}"."#{parent}" WHERE team_id = #{team_id})|
      end)
      |> Enum.sort()
      |> Enum.map(fn {table, clauses} -> {table, Enum.join(clauses, " OR ")} end)

    Enum.concat([
      children,
      Enum.map(@team_tables, &{&1, "team_id = #{team_id}"}),
      [{"teams", "id = #{team_id}"}]
    ])
  end

  # The keys are checked at commit, when every row is gone.
  defp delete_rows(%Team{id: team_id}) do
    Repo.query!("SET CONSTRAINTS ALL DEFERRED")

    for {table, where} <- scopes(team_id) do
      Repo.query!(~s|DELETE FROM "#{table}" WHERE #{where}|)
    end
  end

  # Jobs waiting to run for the team. One running now finds the team gone.
  defp cancel_jobs(%Team{id: team_id}) do
    Repo.query!(
      "DELETE FROM oban_jobs WHERE state IN ('available', 'scheduled', 'retryable') AND args->'team_id' = to_jsonb($1::bigint)",
      [team_id]
    )
  end

  # The team's rows, before anything is deleted.
  defp take_snapshot(%Team{id: team_id}) do
    schema = copy_name(team_id, DateTime.utc_now())
    {:ok, _} = Repo.transaction(fn -> write_copy(schema, team_id) end, timeout: @timeout)
    schema
  end

  @doc "Pure. The schema that holds team `team_id`'s copy taken at `now`: its id and the time."
  def copy_name(team_id, now),
    do: "deleted_team_#{team_id}_#{Calendar.strftime(now, "%Y%m%d%H%M%S")}"

  @doc "Pure. `{:ok, {team_id, taken_at}}` for a copy's schema, or :error for any other name."
  def parse_copy(name) when is_binary(name) do
    with [_, id, stamp] <- Regex.run(~r/\Adeleted_team_(\d+)_(\d{14})\z/, name),
         <<y::binary-4, m::binary-2, d::binary-2, h::binary-2, min::binary-2, s::binary-2>> <-
           stamp,
         {:ok, taken_at, 0} <- DateTime.from_iso8601("#{y}-#{m}-#{d}T#{h}:#{min}:#{s}Z") do
      {:ok, {String.to_integer(id), taken_at}}
    else
      _ -> :error
    end
  end

  @doc """
  Writes team `team_id`'s rows to a new schema: every table, and in them only this team's
  rows, as `scopes/2` finds them. Run it in a transaction, so a failure leaves nothing.
  """
  def write_copy(schema, team_id) when is_integer(team_id) do
    Repo.query!(~s|CREATE SCHEMA "#{schema}"|)

    for {table, where} <- scopes(team_id) do
      Repo.query!(
        ~s|CREATE TABLE "#{schema}"."#{table}" AS SELECT * FROM "public"."#{table}" WHERE #{where}|
      )
    end

    :ok
  end

  defp drop_copy(schema), do: Repo.query!(~s|DROP SCHEMA "#{schema}" CASCADE|)

  @doc "The copies kept now: `{schema, team_id, taken_at}`."
  def copies do
    %{rows: rows} =
      Repo.query!("SELECT nspname FROM pg_namespace WHERE starts_with(nspname, 'deleted_team_')")

    for [schema] <- rows, {:ok, {team_id, taken_at}} <- [parse_copy(schema)] do
      {schema, team_id, taken_at}
    end
  end

  @doc """
  Deletes snapshots older than #{@snapshot_days} days, each with its team's files in the
  store: nothing can put the team back now. The files stay when the team was restored,
  or a newer snapshot still holds it. A snapshot whose files the store refused to delete
  waits for the next night. Returns how many snapshots went.
  """
  def prune_snapshots(now) do
    cutoff = DateTime.add(now, -@snapshot_days, :day)
    {expired, kept} = Enum.split_with(copies(), fn {_, _, at} -> DateTime.before?(at, cutoff) end)
    restorable = Enum.map(kept, &elem(&1, 1))
    Enum.count(expired, &prune_snapshot(&1, restorable))
  end

  defp prune_snapshot({schema, team_id, _taken_at}, restorable) do
    keep_files? = team_id in restorable or Repo.get(Team, team_id) != nil

    if keep_files? or remove_files(team_id) == :ok do
      drop_copy(schema)
      true
    else
      false
    end
  end

  defp remove_files(team_id) do
    case FileStore.delete_all(:teams, team_id) do
      {:error, reason} when reason != :off ->
        Logger.warning("Team #{team_id}'s files not deleted: #{inspect(reason)}")
        :error

      _deleted_or_no_store ->
        :ok
    end
  end
end
