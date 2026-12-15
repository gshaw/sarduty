defmodule App.Operation.MarkProblemFixed do
  @moduledoc """
  A team admin marks a problem a check found fixed (#407), and picks whether that
  returns the item to service. The item's status is the one record of out of service
  (R32), so marking fixed never changes it by itself.

  `ask/2` reads the item from the service for the confirm, and `confirm/3` words it: an
  item the service has Unserviceable offers "Mark fixed and return to service" and names
  every other open problem. `plan/5` decides what marking fixed does: both pure. `call/6`
  runs under the item's lock (SaveCheck.locked/2), which saving a check and Retire item
  take too. The return reads the item again under it and sends In service first, then
  closes the problem, so a refusal never closes one it didn't return. Closing alone
  writes nothing to the service, so it works while the service can't be read (AS18).
  See docs/checklists.md.
  """

  alias App.Accounts.User
  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentProblem
  alias App.Model.Team
  alias App.Operation.ApplyEdit
  alias App.Operation.SaveCheck
  alias Service.Format

  @doc """
  What the confirm needs: `%{problem:, others:, status:}`, `others` the item's other
  open problems and `status` the service's `{:ok, status}` or `{:error, text}`. Nil for
  a problem not on the team.
  """
  def ask(%Team{} = team, problem_id) do
    with %EquipmentProblem{equipment_item: item} = problem <-
           EquipmentProblem.get(team, problem_id) do
      others = item |> EquipmentProblem.open_for_item() |> Enum.reject(&(&1.id == problem.id))
      %{problem: problem, others: others, status: SaveCheck.service_status(team, item)}
    end
  end

  @doc """
  The confirm's words, from ask/2's: `%{question:, body:, choices:, warning:, shown:}`.
  `shown` is the ids of the open problems it names, which the return checks against.
  """
  def confirm(%EquipmentProblem{equipment_item: item} = problem, others, status) do
    base = %{
      question: "Mark “#{problem.line_text}” fixed?",
      body: nil,
      choices: [],
      warning: nil,
      shown: []
    }

    case status do
      {:ok, "unserviceable"} ->
        %{
          base
          | body: Enum.join(["#{item.title} is Unserviceable." | others_sentence(others)], " "),
            choices: [{"fixed", "Mark fixed"}, {"return", "Mark fixed and return to service"}],
            shown: Enum.map(others, & &1.id)
        }

      {:ok, _status} ->
        base

      {:error, text} ->
        %{base | warning: text}
    end
  end

  defp others_sentence([]), do: []

  defp others_sentence(others) do
    names = others |> Enum.map(&"“#{&1.line_text}”") |> Format.and_list()

    sentence =
      others
      |> length()
      |> Format.count(
        one: "Its other open problem: #{names}.",
        many: "Its other open problems: #{names}."
      )

    [sentence]
  end

  @doc """
  What marking `problem` fixed does, as it is when it's marked, with `open` the item's
  open problems then, `shown` the ids of the ones the confirm named, `choice` `:fixed` or
  `:return`, and `status` the item's status in the service, read for a return.
  `{:close, nil}` closes it with no write; `{:close, row}` sends In service first;
  `{:error, :closed}` when it closed since; and `{:error, :found_since}` when a return
  finds an open problem the confirm didn't name.
  """
  def plan(%EquipmentProblem{closed_at: %DateTime{}}, _open, _shown, _choice, _status),
    do: {:error, :closed}

  def plan(%EquipmentProblem{}, _open, _shown, :fixed, _status), do: {:close, nil}

  def plan(%EquipmentProblem{} = problem, open, shown, :return, status) do
    found_since? = Enum.any?(open, &(&1.id != problem.id and &1.id not in shown))

    cond do
      found_since? -> {:error, :found_since}
      status == "unserviceable" -> {:close, return_row(problem.equipment_item)}
      true -> {:close, nil}
    end
  end

  defp return_row(%EquipmentItem{} = item) do
    %ChangeSetRow{
      action: :update_equipment_item,
      d4h_record_id: item.d4h_equipment_id,
      old_value: %{"status" => "unserviceable"},
      new_value: %{"status" => "operational"}
    }
  end

  @doc """
  Marks the team's problem `id` fixed, by `user` at `now`, with `choice` and `shown` as
  plan/5 takes them. `{:ok, :fixed}`, `{:ok, :returned}` when the item went back in
  service, or `{:error, reason}`: `:closed`, `:found_since`, `:not_found`, or the
  service's error text, and the problem stays open then.
  """
  def call(%Team{} = team, id, choice, shown, %User{} = user, now)
      when choice in [:fixed, :return] do
    case EquipmentProblem.get(team, id) do
      nil ->
        {:error, :not_found}

      %EquipmentProblem{equipment_item: item} ->
        SaveCheck.locked(item, fn -> mark(team, id, choice, shown, user, now) end)
    end
  end

  defp mark(team, id, choice, shown, user, now) do
    problem = EquipmentProblem.get(team, id)
    item = problem.equipment_item
    open = EquipmentProblem.open_for_item(item)

    with :ok <- still_open(problem),
         {:ok, status} <- status_for(team, item, choice),
         {:close, row} <- plan(problem, open, shown, choice, status),
         {:ok, done} <- send_row(team, user, row, now) do
      EquipmentProblem.close_open(item, [problem.id], :fixed, user, now)
      {:ok, done}
    end
  end

  defp still_open(%EquipmentProblem{closed_at: nil}), do: :ok
  defp still_open(_closed), do: {:error, :closed}

  defp status_for(_team, _item, :fixed), do: {:ok, nil}
  defp status_for(team, item, :return), do: SaveCheck.service_status(team, item)

  defp send_row(_team, _user, nil, _now), do: {:ok, :fixed}

  defp send_row(team, user, row, now) do
    with {:ok, _applied} <- ApplyEdit.call_row(team, user, row, now, source: :checks),
         do: {:ok, :returned}
  end
end
