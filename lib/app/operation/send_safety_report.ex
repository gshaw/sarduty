defmodule App.Operation.SendSafetyReport do
  @moduledoc """
  A team admin accepts a safety report into D4H, or changes one D4H has (#841). Each is
  one change set, source `safety_reports`, applied at once:

  - **Accept** a member's report: write it, attach each photo or PDF, and approve it.
    Then SAR Duty keeps D4H's id, says who accepted it and when, and deletes its copy of
    the files. A report written in D4H and not approved yet is only approved.
  - **Change** one D4H has: D4H refuses a change to an approved report (live test 6), so
    an accepted one is unapproved, changed, and approved again. A waiting one D4H has is
    only changed. The copy takes the change once D4H has it.

  A step that doesn't go stops the steps after it (ApplyChangeSet). The report says so,
  and Send again applies the same set: only the steps left go. Another team admin should
  accept a team admin's own report, but they may when they say so, `own: true` (#697).
  """

  alias App.Accounts.User
  alias App.Adapter.D4H
  alias App.Model.ChangeSet
  alias App.Model.ChangeSetRow
  alias App.Model.SafetyReport
  alias App.Model.SafetyReportField
  alias App.Model.SafetyReportFile
  alias App.Model.Team
  alias App.Operation.ApplyChangeSet
  alias App.Operation.SaveCustomFields
  alias App.Operation.SaveSafetyReport
  alias App.Repo

  @doc """
  Accepts a waiting report. `{:ok, report}` once it is approved in D4H. Otherwise
  `{:error, :decided}`, `{:error, :own}` for the `member:`'s own without `own: true`, or
  `{:error, text}` saying what didn't go, or which field D4H needs that is empty.

  `answers:` are the team admin's answers to the report's fields from its page, by D4H
  field id. SAR Duty fills in the reporter's details from the member who wrote it and the
  accepter's from `member:`, the team admin's own member, or their email (#841 step 3).
  """
  def accept(%Team{} = team, %SafetyReport{team_id: team_id} = report, user, now, opts)
      when team_id == team.id and is_struct(user, User) do
    if SafetyReport.own?(report, Keyword.fetch!(opts, :member)) and opts[:own] != true,
      do: {:error, :own},
      else: SaveSafetyReport.locked(report, fn -> accept_now(team, report, user, now, opts) end)
  end

  defp accept_now(team, report, user, now, opts) do
    with {:ok, current} <- current(team, report, &(&1.status == :waiting)) do
      if SafetyReport.steps_left(current) != [],
        do: send_set(team, current, current.change_set, user, now),
        else: accept_answered(team, current, user, now, opts)
    end
  end

  defp accept_answered(team, current, user, now, opts) do
    fields = SafetyReportField.get_all(team.id)
    values = accept_values(current, fields, user, opts)

    case SafetyReportField.missing(fields, values) do
      [] ->
        {current, rows} = answered_rows(current, values)
        send_set(team, current, propose(team, current, rows, user), user, now)

      missing ->
        {:error, missing_text(missing)}
    end
  end

  @doc """
  Pure. What Accept, or a change to an accepted report, says when fields D4H needs are
  empty. A title often ends in a question mark, so the full stop goes only where it
  doesn't.
  """
  def missing_text(missing) do
    titles = Enum.map_join(missing, ", ", & &1.title)
    noun = if length(missing) == 1, do: "the field", else: "the fields"
    text = "Answer #{noun} needed to accept: #{titles}"
    if String.ends_with?(text, [".", "?", "!"]), do: text, else: text <> "."
  end

  @doc """
  Pure. The report's field answers as Accept sends them, from `fields`, the team's: the
  values it has, the team admin's `answers:`, and what SAR Duty fills in.
  """
  def accept_values(%SafetyReport{} = report, fields, user, opts) do
    fills = fills(report, fields, user, opts)

    answers =
      fields
      |> asks(fills)
      |> SaveCustomFields.custom_values(opts[:answers] || %{})

    (report.custom_values || %{})
    |> Map.merge(answers)
    |> Map.merge(fills)
    |> Map.reject(fn {_id, value} -> is_nil(value) end)
  end

  @doc """
  Pure. The fields a team admin answers on the report, in D4H's order: theirs, and one
  D4H needs that SAR Duty can't fill in, such as the reporter's name on a report written
  in D4H, or the mobile phone of a member with none. `member:` is the team admin's own.
  """
  def team_admin_asks(%SafetyReport{} = report, fields, user, opts),
    do: asks(fields, fills(report, fields, user, opts))

  defp fills(report, fields, user, opts),
    do: SafetyReportField.fills(fields, report.member, opts[:member], user.email)

  defp asks(fields, fills) do
    unfilled =
      for field <- SafetyReportField.filled_fields(fields),
          field.required,
          not Map.has_key?(fills, Integer.to_string(field.d4h_custom_field_id)),
          do: field

    asked = SafetyReportField.team_admin_fields(fields) ++ unfilled
    Enum.filter(fields, &(&1 in asked))
  end

  defp answered_rows(current, values) do
    if SafetyReport.in_d4h?(current) do
      changed = changed_answers(current.custom_values, values)

      update =
        if changed == %{}, do: [], else: [update_row(current, %{"custom_values" => changed})]

      {current, update ++ accept_rows(current)}
    else
      current = current |> Ecto.Changeset.change(custom_values: values) |> Repo.update!()
      {current, accept_rows(current)}
    end
  end

  @doc """
  A team admin saves their answers to a waiting report's fields from its page, and it
  keeps waiting: in SAR Duty for one D4H doesn't have, and in D4H at once for one it
  has. `{:ok, report}`, `{:error, :decided}`, or `{:error, text}`. `member:` is the team
  admin's own, as for team_admin_asks/4.
  """
  def save_answers(
        %Team{} = team,
        %SafetyReport{team_id: team_id} = report,
        answers,
        user,
        now,
        opts \\ []
      )
      when team_id == team.id and is_struct(user, User) do
    report = Repo.preload(report, :member)
    fields = team_admin_asks(report, SafetyReportField.get_all(team.id), user, opts)

    if SafetyReport.in_d4h?(report),
      do: save_answers_in_d4h(team, report, fields, answers, user, now),
      else: SaveSafetyReport.save_answers(team, report, fields, answers)
  end

  defp save_answers_in_d4h(team, report, fields, answers, user, now) do
    SaveSafetyReport.locked(report, fn ->
      with {:ok, current} <- current(team, report, &answerable?/1),
           do:
             send_answers(
               team,
               current,
               SaveCustomFields.custom_values(fields, answers),
               user,
               now
             )
    end)
  end

  # A send with steps left finishes first, or this change would discard it.
  defp answerable?(report),
    do: report.status == :waiting and SafetyReport.steps_left(report) == []

  defp send_answers(team, current, answers, user, now) do
    values =
      (current.custom_values || %{})
      |> Map.merge(answers)
      |> Map.reject(fn {_id, value} -> is_nil(value) end)

    case changed_answers(current.custom_values, values) do
      empty when empty == %{} ->
        {:ok, current}

      changed ->
        row = update_row(current, %{"custom_values" => changed})
        send_set(team, current, propose(team, current, [row], user), user, now)
    end
  end

  # The answers that differ, nil for one taken away, as D4H's change takes them.
  defp changed_answers(old, new) do
    old = old || %{}
    new = new || %{}
    keys = Enum.uniq(Map.keys(old) ++ Map.keys(new))
    for key <- keys, old[key] != new[key], into: %{}, do: {key, new[key]}
  end

  defp update_row(current, new_value) do
    old =
      case new_value do
        %{"custom_values" => changed} ->
          %{
            "custom_values" =>
              Map.new(changed, fn {id, _value} -> {id, (current.custom_values || %{})[id]} end)
          }

        _other ->
          %{}
      end

    %ChangeSetRow{
      action: :update_safety_report,
      d4h_record_id: current.d4h_safety_report_id,
      old_value: old,
      new_value: new_value
    }
  end

  @doc """
  Changes a report D4H has with the form's `params`: an accepted one, or a waiting one
  written in D4H. `{:ok, report}`, `{:error, changeset}` for the form, `{:error,
  :decided}`, or `{:error, text}`.
  """
  def change(%Team{} = team, %SafetyReport{team_id: team_id} = report, params, user, now, choices)
      when team_id == team.id and is_struct(user, User) do
    SaveSafetyReport.locked(report, fn ->
      with {:ok, current} <- current(team, report, &SafetyReport.in_d4h?/1),
           {:ok, changed} <- changed(team, current, params, choices) do
        send_change(team, current, Repo.preload(changed, :activity, force: true), user, now)
      end
    end)
  end

  defp changed(team, current, params, choices) do
    current
    |> SaveSafetyReport.changeset(params, choices)
    |> keep_in_d4h(current, D4H.service_name(team))
    |> keep_answered(current, team)
    |> Ecto.Changeset.apply_action(:update)
  end

  # A null location or activity on a D4H report is untried (D4H.safety_report_json/1), so
  # neither is taken off there: the change would go and D4H would keep the old one.
  defp keep_in_d4h(changeset, current, service) do
    changeset
    |> refuse_clear(
      current.activity_id,
      :activity_id,
      :activity_id,
      "#{service} can't take the activity off a report."
    )
    |> refuse_clear(
      current.coordinate,
      :coordinate,
      :address,
      "#{service} can't take the place off a report."
    )
  end

  # D4H won't approve it again with a field it needs empty (live test 3), and the change
  # unapproves it first, so it would stay unapproved.
  defp keep_answered(changeset, %SafetyReport{status: :accepted}, team) do
    values = Ecto.Changeset.get_field(changeset, :custom_values)

    missing = team.id |> SafetyReportField.get_all() |> SafetyReportField.missing(values)

    filled = SafetyReportField.filled_fields(missing)

    Enum.reduce(missing, changeset, fn field, changeset ->
      # Change report has no input for a SAR Duty fill-in, so its error stays on the form.
      opts =
        if field in filled, do: [], else: [input_id: "custom-field-#{field.d4h_custom_field_id}"]

      Ecto.Changeset.add_error(changeset, :custom_values, missing_text([field]), opts)
    end)
  end

  defp keep_answered(changeset, _report, _team), do: changeset

  defp refuse_clear(changeset, nil, _field, _error_field, _text), do: changeset

  defp refuse_clear(changeset, _old, field, error_field, text) do
    if Ecto.Changeset.get_field(changeset, field),
      do: changeset,
      else: Ecto.Changeset.add_error(changeset, error_field, text)
  end

  defp send_change(team, current, changed, user, now) do
    case change_rows(current, changed) do
      [] -> {:ok, current}
      rows -> send_set(team, current, propose(team, current, rows, user), user, now)
    end
  end

  @doc """
  Sends the steps left from the report's last set. `{:ok, report}`, `{:error, :decided}`
  when none are left, or `{:error, text}`. `without:` lists the ids of files the store
  lost that the team admin agreed to go on without.
  """
  def send_again(%Team{} = team, %SafetyReport{team_id: team_id} = report, user, now, opts \\ [])
      when team_id == team.id and is_struct(user, User) do
    SaveSafetyReport.locked(report, fn ->
      with {:ok, current} <- current(team, report, &(SafetyReport.steps_left(&1) != [])) do
        send_set(team, current, current.change_set, user, now, opts[:without])
      end
    end)
  end

  defp current(team, report, allowed?) do
    case Repo.get_by(SafetyReport, id: report.id, team_id: team.id) do
      %SafetyReport{} = current ->
        current = Repo.preload(current, [:activity, :member, :files, change_set: :rows])
        if allowed?.(current), do: {:ok, current}, else: {:error, :decided}

      nil ->
        {:error, :decided}
    end
  end

  defp propose(team, current, rows, user) do
    if current.change_set, do: ChangeSet.discard!(current.change_set, DateTime.utc_now())

    set =
      ChangeSet.propose!(
        %ChangeSet{team_id: team.id, source: :safety_reports, proposed_by_user_id: user.id},
        rows
      )

    current |> Ecto.Changeset.change(change_set_id: set.id) |> Repo.update!()
    set
  end

  @doc """
  Pure. Accept's rows: for a report D4H doesn't have, write it, attach each file, and
  approve it, the last two on the report the first writes. For one D4H has, approve it,
  after any file it doesn't have yet.
  """
  def accept_rows(%SafetyReport{} = report) do
    id = report.d4h_safety_report_id

    create =
      if SafetyReport.in_d4h?(report),
        do: [],
        else: [
          %ChangeSetRow{action: :create_safety_report, old_value: %{}, new_value: values(report)}
        ]

    attach = for file <- report.files, is_nil(file.d4h_document_id), do: attach_row(file, id)
    Enum.concat([create, attach, [approve_row(:approve_safety_report, id)]])
  end

  @doc """
  Pure. Change's rows, from the report as it is and `changed`, the form's: only what
  changed, with an accepted report unapproved first and approved again after.
  """
  def change_rows(%SafetyReport{} = report, %SafetyReport{} = changed) do
    id = report.d4h_safety_report_id
    old = values(report)
    new = changed_values(old, values(changed))

    update = %ChangeSetRow{
      action: :update_safety_report,
      d4h_record_id: id,
      old_value: old_values(old, new),
      new_value: new
    }

    case {new, report.status} do
      {empty, _status} when empty == %{} ->
        []

      {_new, :accepted} ->
        [
          approve_row(:unapprove_safety_report, id),
          update,
          approve_row(:approve_safety_report, id)
        ]

      {_new, _waiting} ->
        [update]
    end
  end

  defp old_values(old, new) do
    taken = Map.take(old, Map.keys(new))

    case new do
      %{"custom_values" => answers} ->
        was = old["custom_values"] || %{}
        Map.put(taken, "custom_values", Map.new(answers, fn {id, _value} -> {id, was[id]} end))

      _other ->
        taken
    end
  end

  @target ["target_kind", "d4h_activity_id"]

  # D4H takes the activity's type and id together.
  defp changed_values(old, new) do
    changed =
      for {key, value} <- new,
          key != "custom_values",
          old[key] != value,
          into: %{},
          do: {key, value}

    answers = changed_answers(old["custom_values"], new["custom_values"])
    changed = if answers == %{}, do: changed, else: Map.put(changed, "custom_values", answers)

    if Enum.any?(@target, &Map.has_key?(changed, &1)),
      do: Map.merge(changed, Map.take(new, @target)),
      else: changed
  end

  defp attach_row(%SafetyReportFile{} = file, id) do
    %ChangeSetRow{
      action: :attach_safety_report_document,
      d4h_record_id: id,
      old_value: %{},
      new_value:
        in_set(
          %{"file_id" => file.id, "file_name" => file.file_name, "d4h_safety_report_id" => id},
          id
        )
    }
  end

  defp approve_row(action, id) do
    %ChangeSetRow{
      action: action,
      d4h_record_id: id,
      old_value: %{},
      new_value: in_set(%{"approved" => action == :approve_safety_report}, id)
    }
  end

  defp in_set(value, nil), do: Map.put(value, "created_in_set", true)
  defp in_set(value, _id), do: value

  @doc """
  Pure. What D4H gets for a report, as D4H's create takes it, with the
  report's own activity id beside D4H's, for the copy. `activity` must be loaded.
  """
  def values(%SafetyReport{} = report) do
    activity = report.activity && report.activity_id && report.activity

    %{
      "d4h_category_id" => report.d4h_category_id,
      "d4h_severity_id" => report.d4h_severity_id,
      "starts_at" => ApplyChangeSet.iso(report.starts_at),
      "description" => report.description,
      "cause" => report.cause,
      "measures" => report.measures,
      "place" => report.address,
      "location" => report.coordinate,
      "activity_id" => activity && activity.id,
      "target_kind" => activity && activity.activity_kind,
      "d4h_activity_id" => activity && activity.d4h_activity_id,
      "custom_values" => report.custom_values || %{}
    }
  end

  defp send_set(team, current, set, user, now, without \\ []) do
    SaveSafetyReport.team_locked(team, fn ->
      apply_set(team, current, set, user, now, without)
    end)
  end

  defp apply_set(team, current, set, user, now, without) do
    opts = [documents: documents(current, set), without: without]

    case ApplyChangeSet.call(team, set, user, now, opts) do
      {:ok, _rows} ->
        rows = set |> Repo.preload(:rows, force: true) |> Map.fetch!(:rows)
        finish(current, rows, set.proposed_by_user_id, now)

      {:error, :no_team_key} ->
        {:error, "Save your team's access key in team settings first."}

      {:error, error} ->
        {:error, D4H.error_text(team, error)}
    end
  end

  defp documents(current, set) do
    set = Repo.preload(set, :rows, force: true)

    wanted =
      for %ChangeSetRow{action: :attach_safety_report_document, status: status} = row <- set.rows,
          status != :applied,
          do: row.new_value["file_id"]

    for file <- current.files, file.id in wanted, into: %{} do
      case SaveSafetyReport.bytes(current, file) do
        {:ok, bytes} ->
          {file.id, %{bytes: bytes, filename: file.file_name, content_type: file.content_type}}

        {:error, :not_found} ->
          {file.id, :gone}

        {:error, _reason} ->
          {file.id, nil}
      end
    end
  end

  @doc """
  Pure. How the set went, from all its rows: `:done`, or `{:stopped, error}` with the
  first step that didn't go.
  """
  def outcome(rows) do
    case Enum.find(rows, &(&1.status in [:failed, :skipped, :proposed])) do
      nil -> :done
      row -> {:stopped, row.error || "It was not sent."}
    end
  end

  defp finish(current, rows, accepter_id, now) do
    current = keep_progress(current, rows)

    case outcome(rows) do
      :done -> {:ok, done(current, rows, accepter_id, now)}
      {:stopped, error} -> {:error, error}
    end
  end

  # What D4H took, kept even when a later step didn't go: the report's id, each file's
  # document, and the change.
  defp keep_progress(current, rows) do
    applied = Enum.filter(rows, &(&1.status == :applied))
    Enum.each(applied, &keep_document(current.files, &1))
    changes = Enum.flat_map(applied, &kept_fields/1)
    changes = kept_answers(current, applied, changes)

    if changes == [],
      do: current,
      else: current |> Ecto.Changeset.change(changes) |> Repo.update!()
  end

  # Answers D4H took, over what the report has: nil took one away.
  defp kept_answers(current, applied, changes) do
    sent =
      for %ChangeSetRow{action: :update_safety_report, new_value: %{"custom_values" => answers}} <-
            applied,
          reduce: %{},
          do: (acc -> Map.merge(acc, answers))

    if sent == %{} do
      changes
    else
      values =
        (current.custom_values || %{})
        |> Map.merge(sent)
        |> Map.reject(fn {_id, value} -> is_nil(value) end)

      Keyword.put(changes, :custom_values, values)
    end
  end

  defp keep_document(files, %ChangeSetRow{action: :attach_safety_report_document} = row) do
    case Enum.find(files, &(&1.id == row.new_value["file_id"])) do
      nil -> :gone
      file -> file |> Ecto.Changeset.change(d4h_document_id: row.d4h_record_id) |> Repo.update!()
    end
  end

  defp keep_document(_files, _row), do: :ok

  defp kept_fields(%ChangeSetRow{action: :create_safety_report, d4h_record_id: id}),
    do: [d4h_safety_report_id: id]

  defp kept_fields(%ChangeSetRow{action: :update_safety_report, new_value: new_value}),
    do: copy_fields(new_value)

  defp kept_fields(_row), do: []

  defp copy_fields(new_value) do
    Enum.flat_map(new_value, fn
      {"d4h_category_id", id} -> [d4h_category_id: id]
      {"d4h_severity_id", id} -> [d4h_severity_id: id]
      {"starts_at", at} -> [starts_at: time(at)]
      {"description", text} -> [description: text]
      {"cause", text} -> [cause: text]
      {"measures", text} -> [measures: text]
      {"place", place} -> [address: place]
      {"location", location} -> [coordinate: location]
      {"activity_id", id} -> [activity_id: id]
      _other -> []
    end)
  end

  # Approved: accepted, with who accepted it and when the first time, and its files gone
  # from SAR Duty. The page lists the ones D4H took until the next copy lists them from
  # D4H. Who accepted it is who started the send, whose details SAR Duty filled in, even
  # when another team admin sends the steps left.
  defp done(current, rows, accepter_id, now) do
    if Enum.any?(rows, &(&1.action == :approve_safety_report)) do
      decided =
        if current.status == :accepted,
          do: [],
          else: [status: :accepted, decided_by_user_id: accepter_id, decided_at: now]

      accepted =
        current
        |> Ecto.Changeset.change([{:documents, sent_documents(current)} | decided])
        |> Repo.update!()

      SaveSafetyReport.delete_all_files(accepted)
      accepted
    else
      current
    end
  end

  defp sent_documents(current) do
    sent =
      for file <- Repo.preload(current, :files, force: true).files,
          file.d4h_document_id,
          do: SafetyReport.document(file)

    ids = MapSet.new(current.documents, & &1["d4h_document_id"])
    current.documents ++ Enum.reject(sent, &MapSet.member?(ids, &1["d4h_document_id"]))
  end

  defp time(nil), do: nil

  defp time(iso) do
    {:ok, datetime, 0} = DateTime.from_iso8601(iso)
    DateTime.truncate(datetime, :second)
  end
end
