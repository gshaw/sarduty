defmodule App.Operation.SaveSafetyReport do
  @moduledoc """
  A member writes a safety report (#841), changes or deletes it while it waits, or
  deletes it once declined. A team admin changes a waiting one, declines it with a reason
  the member sees, or deletes it as a duplicate or a test. None of these call D4H: a
  report D4H has changes through App.Operation.SendSafetyReport.

  Up to 5 photos or PDFs wait with it in the file store (docs/files.md), put there before
  the rows that say so, and deleted with them. Each change reads the report again under
  its lock, since a team admin may have decided it since the page loaded it.
  """

  import Ecto.Query

  alias App.Accounts.User
  alias App.Adapter.FileStore
  alias App.Model.Activity
  alias App.Model.Member
  alias App.Model.SafetyReport
  alias App.Model.SafetyReportField
  alias App.Model.SafetyReportFile
  alias App.Model.Team
  alias App.Model.TeamNotification
  alias App.Notification
  alias App.Operation.SaveCustomFields
  alias App.Repo
  alias App.Worker.SendSafetyReportEmailWorker

  require Logger

  @activity_days 60

  @doc """
  What the form may pick for `team`: the activities of the last #{@activity_days} days,
  the one the report has, and `activity_id:`, the one it was opened from, whenever it
  is, the categories and severities, the team's clock, and the
  report fields it asks (#841 step 3): the reporter's, and a team admin's too with
  `team_admin?: true`. `asks` names who those are, so a save asks only the fields that
  are still theirs.
  """
  def choices(%Team{} = team, report \\ nil, opts \\ []) do
    activities = activities(team, report, opts)
    categories = SafetyReport.category_options(team)
    severities = SafetyReport.severity_options(team)

    asks = if opts[:team_admin?] == true, do: [:reporter, :team_admin], else: [:reporter]

    %{
      asks: asks,
      fields: asked_fields(team.id, asks, report),
      activities: activities,
      activity_ids: Enum.map(activities, & &1.id),
      categories: categories,
      category_ids: Enum.map(categories, &elem(&1, 1)),
      severities: severities,
      severity_ids: Enum.map(severities, &elem(&1, 1)),
      timezone: team.timezone
    }
  end

  # On an accepted report, a team admin also answers a field SAR Duty fills in that D4H
  # needs and the report lacks: D4H won't approve the change again without it.
  defp asked_fields(team_id, asks, report) do
    fields = SafetyReportField.get_all(team_id)

    missing =
      if :team_admin in asks and match?(%SafetyReport{status: :accepted}, report) do
        fields
        |> SafetyReportField.filled_fields()
        |> SafetyReportField.missing(report.custom_values)
      else
        []
      end

    Enum.filter(fields, &(SafetyReportField.filled_by(&1) in asks or &1 in missing))
  end

  defp activities(team, report, opts) do
    now = opts[:now] || DateTime.utc_now()
    since = DateTime.add(now, -@activity_days, :day)
    current = report && report.activity_id
    from_id = to_id(opts[:activity_id])

    Activity
    |> where([a], a.team_id == ^team.id)
    |> Activity.not_deleted()
    |> where(
      [a],
      (a.started_at >= ^since and a.started_at <= ^now) or a.id == ^from_id or
        a.id == ^(current || -1)
    )
    |> order_by([a], desc: a.started_at, desc: a.id)
    |> Repo.all()
  end

  defp to_id(id) when is_integer(id), do: id

  defp to_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> n
      _other -> -1
    end
  end

  defp to_id(_id), do: -1

  @doc """
  Who writes reports on the page: the member logged in, or a team admin's own member, by
  email, so a team admin writes them with member logins off (#841 pick 11). Nil for
  anyone else.
  """
  def writer(%Team{}, %Member{} = member, _team_admin?, _user), do: member

  def writer(%Team{} = team, nil, true = _team_admin?, %User{} = user),
    do: Member.find_by_email(team, user.email, DateTime.utc_now())

  def writer(%Team{}, nil, _team_admin?, _user), do: nil

  @doc """
  A member writes a report. `files` are `%{bytes:, file_name:}` from the upload. `{:ok,
  report}`, or `{:error, changeset}` with a file's problem on `:files`. Notifications'
  Safety reports row gets an email each at once (#847), queued with the report.
  """
  def write(%Member{} = member, params, files, choices) do
    report = %SafetyReport{team_id: member.team_id, member_id: member.id}
    changeset = changeset(report, params, choices)

    with {:ok, prepared} <- prepare(files, 0, changeset) do
      readers = if changeset.valid?, do: readers(member), else: []

      changeset
      |> save(prepared, fn cs, stored -> rows(cs, stored, &Repo.insert/1, readers) end)
      |> Team.to_do_changed(member.team_id)
    end
  end

  defp readers(member) do
    now = DateTime.utc_now()
    team = Repo.get!(Team, member.team_id)

    if Notification.on?(team, :safety_reports),
      do: team |> TeamNotification.get_recipients(:safety_reports, now) |> email_to(member),
      else: []
  end

  @doc """
  Pure. Who of `recipients` gets the email about `writer`'s report: all but anyone with
  the writer's email, who knows already.
  """
  def email_to(recipients, %Member{} = writer) do
    own = Service.Email.normalize(writer.email)
    Enum.reject(recipients, &(own != "" and Service.Email.normalize(&1.email) == own))
  end

  @doc """
  The form's changeset: the report's own fields, and its answers from
  `params["fields"]`, by D4H field id, to the fields `choices.asks` answer now. A field
  made restricted or given to someone else after the form opened isn't saved.
  """
  def changeset(%SafetyReport{} = report, params, choices) do
    fields = asked_fields(report.team_id, choices.asks, report)
    answers = SaveCustomFields.custom_values(fields, params["fields"] || %{})

    report
    |> SafetyReport.changeset(params, choices)
    |> SafetyReport.put_answers(answers)
  end

  @doc """
  A team admin answers a waiting report's fields that D4H doesn't have yet, from its
  page, and it keeps waiting. `fields` are the ones a team admin answers. `{:ok,
  report}` or `{:error, :decided}`.
  """
  def save_answers(%Team{} = team, %SafetyReport{team_id: team_id} = report, fields, params)
      when team_id == team.id do
    locked(report, fn ->
      with {:ok, current} <- team_now(team, report, &SafetyReport.member_can_change?/1) do
        answers = SaveCustomFields.custom_values(fields, params)

        current
        |> Ecto.Changeset.change()
        |> SafetyReport.put_answers(answers)
        |> Repo.update()
      end
    end)
  end

  @doc """
  A member changes their report while it waits: new `files`, and `remove_ids`, the ids
  of files it had to take away. `{:error, :decided}` once a team admin has decided it or
  started sending it.
  """
  def change_own(%Member{} = member, %SafetyReport{} = report, params, files, remove_ids, choices) do
    locked(report, fn ->
      with {:ok, current} <- own_now(member, report, &SafetyReport.member_can_change?/1) do
        change_now(current, params, files, remove_ids, choices)
      end
    end)
  end

  @doc """
  A team admin changes a waiting report D4H doesn't have yet, as `change_own/6` does.
  One D4H has changes through App.Operation.SendSafetyReport.
  """
  def change(
        %Team{} = team,
        %SafetyReport{team_id: team_id} = report,
        params,
        files,
        remove_ids,
        choices
      )
      when team_id == team.id do
    locked(report, fn ->
      with {:ok, current} <- team_now(team, report, &SafetyReport.member_can_change?/1),
           do: change_now(current, params, files, remove_ids, choices)
    end)
  end

  defp change_now(current, params, files, remove_ids, choices) do
    current = Repo.preload(current, :files)
    remove_ids = MapSet.new(remove_ids, &to_string/1)

    {removed, kept} =
      Enum.split_with(current.files, &MapSet.member?(remove_ids, to_string(&1.id)))

    changeset = changeset(current, params, choices)

    with {:ok, prepared} <- prepare(files, length(kept), changeset),
         do: save(changeset, prepared, &update_rows(&1, &2, removed))
  end

  @doc """
  A member deletes their report while it waits, or once declined. `:ok`, or `{:error,
  :decided}` once a team admin has accepted it or started sending it.
  """
  def delete_own(%Member{} = member, %SafetyReport{} = report) do
    result =
      locked(report, fn ->
        with {:ok, current} <- own_now(member, report, &SafetyReport.member_can_delete?/1),
             do: delete_now(current)
      end)

    Team.to_do_changed(result, member.team_id)
  end

  @doc """
  A team admin deletes a waiting report D4H doesn't have, a duplicate or a test. SAR Duty
  never deletes one D4H has (#841 pick 9). `:ok` or `{:error, :decided}`.
  """
  def delete(%Team{} = team, %SafetyReport{team_id: team_id} = report) when team_id == team.id do
    result =
      locked(report, fn ->
        with {:ok, current} <- team_now(team, report, &SafetyReport.can_decline?/1),
             do: delete_now(current)
      end)

    Team.to_do_changed(result, team.id)
  end

  defp delete_now(current) do
    current = Repo.preload(current, :files)

    Repo.transaction(fn ->
      Repo.delete!(current)
      delete_files(current, current.files)
    end)

    :ok
  end

  @doc """
  A team admin declines a waiting report with a reason the member sees, and its files are
  deleted. A declined report never reaches D4H. `{:ok, report}`, `{:error, changeset}`,
  or `{:error, :decided}`.
  """
  def decline(%Team{} = team, %SafetyReport{team_id: team_id} = report, reason, user, now)
      when team_id == team.id and is_struct(user, User) do
    result =
      locked(report, fn ->
        with {:ok, current} <- team_now(team, report, &SafetyReport.can_decline?/1),
             do: decline_now(current, reason, user, now)
      end)

    Team.to_do_changed(result, team.id)
  end

  defp decline_now(current, reason, user, now) do
    Repo.transaction(fn ->
      case current |> SafetyReport.decline_changeset(reason, user, now) |> Repo.update() do
        {:ok, declined} ->
          delete_all_files(declined)
          declined

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  @doc """
  Deletes the report's file rows and queues its files' delete from the store, for a report
  accepted into D4H. `:ok`.
  """
  def delete_all_files(%SafetyReport{} = report) do
    report = Repo.preload(report, :files, force: true)
    delete_files(report, report.files)
  end

  def bytes(%SafetyReport{} = report, %SafetyReportFile{} = file),
    do: report |> SafetyReportFile.key(file) |> FileStore.get()

  @doc """
  Runs `fun` while nothing else changes the report: a send to D4H, a member's change or
  delete, a team admin's change, decline, or delete. Take it before a transaction, never
  inside one: a transaction waiting here would hold SQLite's write lock.
  """
  def locked(%SafetyReport{id: id}, fun), do: :global.trans({{SafetyReport, id}, self()}, fun)

  @doc """
  Runs `fun` while nothing else writes the team's reports to D4H or copies them from it.
  An accept writes the report, then its files, then the approval; a copy saved between
  those would add the report twice or delete the one being accepted.
  """
  def team_locked(%Team{id: id}, fun), do: :global.trans({{:safety_reports, id}, self()}, fun)

  # Each file ready to keep, before any transaction: a photo's resize would hold SQLite's
  # write lock (#385). Up to 5 with those it keeps.
  defp prepare(files, kept, changeset) do
    files = files || []

    if kept + length(files) > SafetyReportFile.max(),
      do: file_error(changeset, "Select up to #{SafetyReportFile.max()} photos or PDFs."),
      else: prepare_each(files, [], changeset)
  end

  defp prepare_each([], done, _changeset), do: {:ok, Enum.reverse(done)}

  defp prepare_each([file | rest], done, changeset) do
    case Service.MemberFile.prepare(file.bytes, file.file_name) do
      {:ok, prepared} -> prepare_each(rest, [prepared | done], changeset)
      {:error, text} -> file_error(changeset, "#{file.file_name}: #{text}")
    end
  end

  defp file_error(changeset, text),
    do: {:error, %{Ecto.Changeset.add_error(changeset, :files, text) | action: :insert}}

  # The files go to the store first, then the rows say they're there (docs/files.md). A
  # row that doesn't save takes its files away again.
  defp save(changeset, [], write), do: write.(changeset, [])

  defp save(changeset, prepared, write) do
    if changeset.valid? do
      changeset = put_token(changeset)
      report = Ecto.Changeset.apply_changes(changeset)

      with {:ok, stored} <- put_files(report, prepared),
           do: write_stored(changeset, report, stored, write)
    else
      write.(changeset, [])
    end
  end

  defp write_stored(changeset, report, stored, write) do
    case write.(changeset, stored) do
      {:ok, saved} ->
        {:ok, saved}

      error ->
        delete_files(report, stored)
        error
    end
  rescue
    exception ->
      delete_files(report, stored)
      reraise exception, __STACKTRACE__
  end

  defp update_rows(changeset, stored, removed) do
    Repo.transaction(fn ->
      case rows(changeset, stored, &Repo.update/1, []) do
        {:ok, saved} ->
          delete_files(saved, removed)
          saved

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  # The report, its file rows, and the jobs that email about it commit together, so an
  # email never tells of a report whose files aren't there yet.
  defp rows(changeset, stored, write, readers) do
    Repo.transaction(fn ->
      case write.(changeset) do
        {:ok, saved} ->
          insert_rows(saved, stored)
          Enum.each(readers, &SendSafetyReportEmailWorker.enqueue(saved, &1))
          saved

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  defp put_token(changeset) do
    if Ecto.Changeset.get_field(changeset, :files_token),
      do: changeset,
      else: Ecto.Changeset.put_change(changeset, :files_token, FileStore.new_token())
  end

  defp put_files(report, prepared, stored \\ [])
  defp put_files(_report, [], stored), do: {:ok, Enum.reverse(stored)}

  defp put_files(report, [file | rest], stored) do
    row = %SafetyReportFile{
      file: SafetyReportFile.new_file(file.content_type),
      file_name: file.file_name,
      content_type: file.content_type,
      file_size: byte_size(file.bytes)
    }

    case report |> SafetyReportFile.key(row) |> FileStore.put(file.bytes, file.content_type) do
      :ok ->
        put_files(report, rest, [row | stored])

      {:error, reason} ->
        Logger.warning("Safety report file not stored: #{inspect(reason)}")
        delete_files(report, stored)
        not_kept(report)
    end
  end

  defp not_kept(report) do
    changeset =
      report
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.add_error(:files, "SAR Duty could not keep the files. Try again.")

    {:error, %{changeset | action: :insert}}
  end

  defp insert_rows(saved, stored) do
    for row <- stored, do: Repo.insert!(%{row | safety_report_id: saved.id})
  end

  defp delete_files(report, files) do
    ids = for file <- files, file.id, do: file.id
    keys = for file <- files, do: SafetyReportFile.key(report, file)

    Repo.transaction(fn ->
      SafetyReportFile |> where([f], f.id in ^ids) |> Repo.delete_all()
      FileStore.delete_later(keys)
    end)

    :ok
  end

  defp team_now(team, report, allowed?) do
    current = Repo.get_by(SafetyReport, id: report.id, team_id: team.id)
    if current && allowed?.(current), do: {:ok, current}, else: {:error, :decided}
  end

  defp own_now(member, report, allowed?) do
    current =
      Repo.get_by(SafetyReport, id: report.id, team_id: member.team_id, member_id: member.id)

    if current && allowed?.(current), do: {:ok, current}, else: {:error, :decided}
  end
end
