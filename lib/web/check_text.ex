defmodule Web.CheckText do
  @moduledoc "Words the checklist pages share (#407). See docs/checklists.md."

  alias App.Model.Check
  alias App.Model.CheckAnswer
  alias App.Model.Checklist
  alias App.Model.EquipmentProblem
  alias App.ViewData.CheckDue
  alias Service.Format

  @doc ~s(The items a checklist covers: "Rope kit A, Rope kit B", "Radio 1 and 3 more", or "No items".)
  def covers([]), do: "No items"
  def covers([one]), do: one.title
  def covers([one, two]), do: "#{one.title}, #{two.title}"

  def covers([first | rest]),
    do: "#{first.title} and #{Format.count(length(rest), one: "1 more", many: "%d more")}"

  @doc ~s(What a checklist covers besides the items now: "Every Truck", or nil for items picked by name.)
  def covers_also(checklist) do
    case Checklist.covered_group(checklist) do
      nil -> nil
      name -> "Every #{name}"
    end
  end

  @doc """
  Next due (R39): when the soonest of a checklist's items is due, naming it when it's
  due now and the checklist covers more than one, "Now, Rope kit A"; How often's words
  with nothing due; nil with no items. `entry` is CheckDue.load/3's.
  """
  def next_due(%{items: []}, _checklist, _today), do: nil

  def next_due(entry, checklist, today) do
    case CheckDue.soonest(entry) do
      nil ->
        Checklist.how_often_label(checklist.how_often)

      {due, item} ->
        words = Format.next_due(due, today)
        now? = not Date.after?(due, today)
        if now? and length(entry.items) > 1, do: "#{words}, #{item.title}", else: words
    end
  end

  @doc ~s(An item's due words on a checklist: "Due since Dec 7.", or How often's words with nothing due, "Before each use.")
  def due_words(nil, checklist, _today), do: "#{Checklist.how_often_label(checklist.how_often)}."
  def due_words(due, _checklist, today), do: Format.due_words(due, today)

  @doc ~s(A week of Last 12 weeks, for screen readers: "Week of Dec 7: found a problem".)
  def week_label(%{monday: monday, state: state}, today),
    do: "Week of #{Format.day_in_year(monday, today)}: #{week_words(state)}"

  defp week_words(:red), do: "found a problem"
  defp week_words(:amber), do: "missed a check that was due"
  defp week_words(:green), do: "checked"
  defp week_words(:grey), do: "nothing due"

  @doc ~s(A check's result: "OK", or the lines it answered Problem, "2 problems".)
  def result(%Check{} = check) do
    case Check.problem_count(check) do
      0 -> "OK"
      n -> Format.count(n, one: "1 problem", many: "%d problems")
    end
  end

  @doc ~s(An answer as a check's page reads it.)
  def answer(%CheckAnswer{answer: :ok}), do: "OK"
  def answer(%CheckAnswer{answer: :problem}), do: "Problem"
  def answer(%CheckAnswer{answer: :skip}), do: "Skipped"
  def answer(%CheckAnswer{answer: :here}), do: "Here"
  def answer(%CheckAnswer{answer: :missing}), do: "Missing"

  @doc ~s(The state of the problem an answer reported: "Open", "Fixed on Dec 15, 2026", or retired.)
  def problem_state(%EquipmentProblem{closed_at: nil}, _item, _timezone), do: "Open"

  def problem_state(%EquipmentProblem{closed_as: :fixed, closed_at: at}, _item, timezone),
    do: "Fixed on #{Format.date_short(at, timezone)}"

  def problem_state(%EquipmentProblem{closed_as: :retired, closed_at: at}, item, timezone),
    do: "Closed when #{item.title} was retired on #{Format.date_short(at, timezone)}"

  @doc ~s(A Problem answer whose box was checked: "Took Truck 1 out of service" when the check's write applied, or "Asked to …".)
  def out_of_service(%Check{change_set_row_id: nil}, item),
    do: "Asked to take #{item.title} out of service"

  def out_of_service(%Check{}, item), do: "Took #{item.title} out of service"

  @doc ~s(Status's hint while a check took the item out: "Since Cameron Ruiz's Weekly truck check on Dec 14.")
  def out_of_service_since(%Check{} = check, team) do
    today = Service.Period.today(DateTime.utc_now(), team.timezone)
    day = check.inserted_at |> Service.Period.today(team.timezone) |> Format.day_in_year(today)

    case check.member do
      %{name: name} -> "Since #{name}'s #{check.checklist_name} on #{day}."
      nil -> "Since a #{check.checklist_name} on #{day}."
    end
  end

  @doc ~s(A reading as people read it: "128,410", or a decimal as written.)
  def reading(value) do
    case Integer.parse(value) do
      {n, ""} -> Format.number(n)
      _other -> value
    end
  end
end
