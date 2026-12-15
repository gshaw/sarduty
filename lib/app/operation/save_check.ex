defmodule App.Operation.SaveCheck do
  @moduledoc """
  Saves a member's check of one item (#407): an answer for each line, the readings, and
  a problem for each new fault. A Problem answer on a line with an open problem on the
  item reports that one, so a line is never open twice (AS2). A Problem answer whose box
  is checked asks to take the item out of service.

  `read_form/3` checks what the run page sent and `plan/4` matches the answers to the
  item's open problems and decides the status write: both pure. `call/6` runs under a
  lock on the item (`locked/2`), which Mark fixed and Retire item take too, so an answer
  never links to a problem as it closes, and a check never writes Unserviceable over a
  retire. Under it, it checks again that the team has checklists, that the checklist
  still covers the item, and that it hasn't changed since the page opened. The check is
  saved before the status is sent, so a refusal never loses it. See docs/checklists.md.
  """

  alias App.Accounts.User
  alias App.Adapter.D4H
  alias App.Model.ChangeSetRow
  alias App.Model.Check
  alias App.Model.CheckAnswer
  alias App.Model.Checklist
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentProblem
  alias App.Model.Member
  alias App.Model.Team
  alias App.Operation.ApplyEdit
  alias App.Repo

  @no_answer "Select OK, Problem, or Skip."
  @no_note "Say what's wrong."
  @not_a_number "Enter a number, like 128655."

  @doc """
  Runs `fun` holding the item's lock, which saving a check, Mark fixed, and Retire item
  take before any transaction, so one waits for another. In memory, on the one machine.
  """
  def locked(%EquipmentItem{id: id}, fun), do: :global.trans({{EquipmentItem, id}, self()}, fun)

  @doc """
  The run page's answers and readings, read against `checklist`. `params` has
  `"answers"`, `%{line_key => %{"answer" => "ok" | "problem" | "skip", "note" => _,
  "out_of_service" => "true"}}`, and `"readings"`, `%{name => text}`. `shown` is the
  open problems the page showed, by line key: a Problem on such a line needs no note.
  `{:ok, %{answers:, readings:}}`, with answers by line key as `%{answer:, note:,
  out_of_service:}` and readings as the check keeps them, or
  `{:error, errors}`, a message by `{:line, key}` or `{:reading, name}`.
  """
  def read_form(%Checklist{} = checklist, params, shown) do
    answers = Map.get(params, "answers", %{})
    readings = Map.get(params, "readings", %{})

    {read_answers, answer_errors} =
      checklist |> Checklist.check_lines() |> read_answers(answers, shown)

    {read_readings, reading_errors} = read_readings(checklist.readings, readings)
    errors = Map.merge(answer_errors, reading_errors)

    if errors == %{},
      do: {:ok, %{answers: read_answers, readings: read_readings}},
      else: {:error, errors}
  end

  defp read_answers(lines, answers, shown) do
    Enum.reduce(lines, {%{}, %{}}, fn line, {read, errors} ->
      key = Checklist.line_key(line)

      case read_answer(Map.get(answers, key, %{}), is_map_key(shown, key)) do
        {:ok, answer} -> {Map.put(read, key, answer), errors}
        {:error, message} -> {read, Map.put(errors, {:line, key}, message)}
      end
    end)
  end

  defp read_answer(given, shown?) do
    note = given |> Map.get("note", "") |> to_string() |> String.trim()
    out? = given["out_of_service"] in [true, "true"]

    case answer(given["answer"]) do
      nil ->
        {:error, @no_answer}

      :problem when note == "" and not shown? ->
        {:error, @no_note}

      :problem ->
        {:ok, %{answer: :problem, note: if(note != "", do: note), out_of_service: out?}}

      answer ->
        {:ok, %{answer: answer, note: nil, out_of_service: false}}
    end
  end

  defp answer("ok"), do: :ok
  defp answer("problem"), do: :problem
  defp answer("skip"), do: :skip
  defp answer(_other), do: nil

  defp read_readings(names, readings) do
    {read, errors} =
      Enum.reduce(names, {[], %{}}, fn name, {read, errors} ->
        case number(Map.get(readings, name, "")) do
          nil -> {read, Map.put(errors, {:reading, name}, @not_a_number)}
          value -> {[%{"name" => name, "value" => value} | read], errors}
        end
      end)

    {Enum.reverse(read), errors}
  end

  defp number(text) do
    text = text |> to_string() |> String.replace([",", " "], "")
    if text =~ ~r/\A-?\d+(\.\d+)?\z/, do: text
  end

  @doc """
  What saving writes, from the checklist's `lines`, the answers read by `read_form/3`,
  and `open`, the item's open problems when it saves, against `shown`, the ones the page
  showed by line key. Each line answered Problem reports the open problem on its line,
  keeping its note, or opens a new one. When a problem the page showed has closed since,
  nothing is saved: `{:error, {:closed, keys}}`, so the page shows those lines as new.

  `status` is the item's status as the service has it, read under the lock, or nil when
  it wasn't read. A Problem answer whose box is checked takes an item the service has In
  service out, with one row; with any other status the check only asks (R31).
  `{:ok, %{answers:, row:}}`: answers each `%{position:, heading:, text:, answer:, note:,
  out_of_service:, problem:}`, where `problem` is `{:open, id}`, `:new`, or nil; and
  `row` the status row, or nil.
  """
  def plan(%{lines: lines, answers: answers, shown: shown}, open, %EquipmentItem{} = item, status) do
    open_by_key = Map.new(open, &{&1.line_key, &1.id})

    case closed_since(answers, shown, open_by_key) do
      [] ->
        planned =
          lines
          |> Enum.with_index()
          |> Enum.map(fn {line, position} -> plan_line(line, position, answers, open_by_key) end)

        {:ok, %{answers: planned, row: status_row(item, asks_out_of_service?(answers), status)}}

      closed ->
        {:error, {:closed, closed}}
    end
  end

  defp closed_since(answers, shown, open_by_key) do
    Enum.sort(
      for {key, %{answer: :problem}} <- answers,
          id = shown[key],
          open_by_key[key] != id,
          do: key
    )
  end

  @doc "Whether a line answered Problem asks to take the item out of service."
  def asks_out_of_service?(answers),
    do: Enum.any?(answers, fn {_key, a} -> a.answer == :problem and a.out_of_service end)

  defp status_row(item, true, "operational") do
    %ChangeSetRow{
      action: :update_equipment_item,
      d4h_record_id: item.d4h_equipment_id,
      old_value: %{"status" => "operational"},
      new_value: %{"status" => "unserviceable"}
    }
  end

  defp status_row(_item, _asks?, _status), do: nil

  defp plan_line(%{"heading" => true, "text" => text}, position, _answers, _open) do
    %{
      position: position,
      heading: true,
      text: text,
      answer: nil,
      note: nil,
      out_of_service: false,
      problem: nil
    }
  end

  defp plan_line(%{"text" => text}, position, answers, open) do
    key = Checklist.line_key(text)
    %{answer: answer, note: note, out_of_service: out?} = Map.fetch!(answers, key)

    problem =
      cond do
        answer != :problem -> nil
        id = open[key] -> {:open, id}
        true -> :new
      end

    %{
      position: position,
      heading: false,
      text: text,
      answer: answer,
      note: note,
      out_of_service: answer == :problem and out?,
      problem: problem
    }
  end

  @doc """
  Saves the check `form` describes on `item`, as `member`, sent by `user`, at `now`.
  `form` is `%{checklist_id:, opened_at:, shown:, answers:, readings:}`: `opened_at` the
  checklist's `updated_at` when the page opened, and the rest as `read_form/3` and
  `plan/4` take them. `{:ok, check, not_taken}`, where `not_taken` is nil, or the
  service's error when a check that asked couldn't take the item out of service; or
  `{:error, reason}`: `:off`, `:not_covered`, `:changed`, or `{:closed, keys}`, and
  nothing is saved then.
  """
  def call(
        %Team{} = team,
        %EquipmentItem{} = item,
        %Member{} = member,
        %User{} = user,
        form,
        now
      ) do
    locked(item, fn ->
      with :ok <- on(team),
           {:ok, item} <- current(item),
           {:ok, checklist} <- covering(team, item, form.checklist_id),
           :ok <- unchanged(checklist, form.opened_at) do
        save(team, item, checklist, {member, user}, form, now)
      end
    end)
  end

  @doc """
  The rechecks that hold for every item of Check several (R53), run once before any
  item saves: `:ok`, or `{:error, reason}` as `call/6` gives it, with `:not_covered`
  when the checklist is gone.
  """
  def ready(%Team{} = team, checklist_id, opened_at) do
    with :ok <- on(team) do
      case Checklist.get(team, checklist_id) do
        nil -> {:error, :not_covered}
        checklist -> unchanged(checklist, opened_at)
      end
    end
  end

  defp save(team, item, checklist, {member, user}, form, now) do
    {status, read_error} = read_if_asked(team, item, form.answers)
    open = EquipmentProblem.open_for_item(item)
    planned_form = %{lines: checklist.lines, answers: form.answers, shown: form.shown}

    with :ok <- still_in_use(status),
         {:ok, planned} <- plan(planned_form, open, item, status) do
      {:ok, check} = insert(item, checklist, member, form.readings, planned.answers, now)
      {check, not_taken} = send_status(team, user, check, planned.row, now)
      {:ok, check, not_taken || read_error}
    end
  end

  # The service's word wins over the copy's, which can trail it: an item it has retired
  # or lost is no longer covered (R13), as after a retire that waited on the lock.
  defp still_in_use(nil), do: :ok

  defp still_in_use(status),
    do: if(status in Checklist.covered_statuses(), do: :ok, else: {:error, :not_covered})

  defp read_if_asked(team, item, answers) do
    if asks_out_of_service?(answers) do
      case service_status(team, item) do
        {:ok, status} -> {status, nil}
        {:error, text} -> {nil, text}
      end
    else
      {nil, nil}
    end
  end

  @doc """
  The item's status as the service has it now, never the copy, which can trail it by 10
  minutes: `{:ok, status}` or `{:error, text}`.
  """
  def service_status(%Team{} = team, %EquipmentItem{} = item) do
    case team
         |> D4H.build_context_from_team()
         |> D4H.fetch_equipment_item(item.d4h_equipment_id) do
      {:ok, %{status: status}} -> {:ok, status}
      {:error, error} -> {:error, D4H.error_text(team, error)}
    end
  end

  defp send_status(_team, _user, check, nil, _now), do: {check, nil}

  defp send_status(team, user, check, row, now) do
    case ApplyEdit.call_row(team, user, row, now, source: :checks) do
      {:ok, applied} ->
        {check |> Ecto.Changeset.change(change_set_row_id: applied.id) |> Repo.update!(), nil}

      {:error, text} ->
        {check, text}
    end
  end

  defp on(team) do
    if team |> Repo.reload!() |> Team.checklists?(), do: :ok, else: {:error, :off}
  end

  defp current(item) do
    case Repo.reload(item) do
      nil -> {:error, :not_covered}
      item -> {:ok, item}
    end
  end

  defp covering(team, item, checklist_id) do
    checklist = Checklist.get(team, checklist_id)

    if checklist && Checklist.covers?(checklist, item),
      do: {:ok, checklist},
      else: {:error, :not_covered}
  end

  defp unchanged(%Checklist{updated_at: at}, at), do: :ok
  defp unchanged(_checklist, _opened_at), do: {:error, :changed}

  defp insert(item, checklist, member, readings, planned, now) do
    Repo.transaction(fn ->
      check =
        Repo.insert!(%Check{
          team_id: item.team_id,
          equipment_item_id: item.id,
          checklist_id: checklist.id,
          member_id: member.id,
          checklist_name: checklist.name,
          readings: readings,
          inserted_at: now,
          updated_at: now
        })

      for line <- planned do
        Repo.insert!(%CheckAnswer{
          team_id: item.team_id,
          check_id: check.id,
          position: line.position,
          heading: line.heading,
          text: line.text,
          answer: line.answer,
          note: line.note,
          out_of_service: line.out_of_service,
          equipment_problem_id: problem_id(line, item, check, now)
        })
      end

      check
    end)
  end

  defp problem_id(%{problem: {:open, id}}, _item, _check, _now), do: id

  defp problem_id(%{problem: :new} = line, item, check, now) do
    problem =
      Repo.insert!(%EquipmentProblem{
        team_id: item.team_id,
        equipment_item_id: item.id,
        check_id: check.id,
        line_text: line.text,
        line_key: Checklist.line_key(line.text),
        note: line.note,
        inserted_at: now,
        updated_at: now
      })

    problem.id
  end

  defp problem_id(_line, _item, _check, _now), do: nil
end
