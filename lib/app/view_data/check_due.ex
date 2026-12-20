defmodule App.ViewData.CheckDue do
  @moduledoc """
  When each checklist's items are due (#407 R38 to R41), read from the copy: the items
  each covers now, their checks on it, and the activities they went on. The rules are
  `App.Model.Checklist.due_on/4` and `strip/4`; this reads what they take. See
  docs/checklists.md.
  """

  import Ecto.Query

  alias App.Model.Check
  alias App.Model.CheckAnswer
  alias App.Model.Checklist
  alias App.Model.EquipmentUsage
  alias App.Model.GroupMember
  alias App.Model.Member
  alias App.Model.Team
  alias App.Repo

  @doc """
  For each of `checklists`, by id: `%{items:, strip:}`, its items now A to Z, each
  `%{item:, due:}` with its due day or nil, and its Last 12 weeks.
  """
  def load(%Team{} = team, checklists, now) do
    items = Checklist.covered_items_by_id(checklists)
    item_ids = items |> Map.values() |> List.flatten() |> Enum.map(& &1.id) |> Enum.uniq()
    checks = checks(Enum.map(checklists, & &1.id), item_ids)
    finishes = finishes(checklists, item_ids)

    Map.new(checklists, fn checklist ->
      histories = Enum.map(items[checklist.id], &history(checklist, &1, checks, finishes))

      {checklist.id,
       %{
         items: Enum.map(histories, &%{item: &1.item, due: due(checklist, &1, now, team)}),
         strip: Checklist.strip(checklist, histories, now, team.timezone)
       }}
    end)
  end

  defp history(checklist, item, checks, finishes) do
    %{
      item: item,
      start: Checklist.start(checklist, item),
      checks: Map.get(checks, {checklist.id, item.id}, []),
      finishes: Map.get(finishes, item.id, [])
    }
  end

  defp due(checklist, history, now, team) do
    last = history.checks |> Enum.map(& &1.at) |> Enum.max(DateTime, fn -> nil end)
    Checklist.due_on(checklist, Map.put(history, :last_check, last), now, team.timezone)
  end

  defp checks([], _item_ids), do: %{}

  defp checks(checklist_ids, item_ids) do
    answers = CheckAnswer.problem_answers()

    problems =
      from a in CheckAnswer,
        where: a.answer in ^answers,
        select: %{check_id: a.check_id}

    Check
    |> where([c], c.checklist_id in ^checklist_ids and c.equipment_item_id in ^item_ids)
    |> join(:left, [c], p in subquery(problems), on: p.check_id == c.id)
    |> group_by([c], c.id)
    |> select([c, p], {c.checklist_id, c.equipment_item_id, c.inserted_at, count(p.check_id) > 0})
    |> Repo.all()
    |> Enum.group_by(
      fn {checklist_id, item_id, _at, _problem?} -> {checklist_id, item_id} end,
      fn {_checklist_id, _item_id, at, problem?} -> %{at: at, problem?: problem?} end
    )
  end

  # Only After each activity needs them.
  defp finishes(checklists, item_ids) do
    if Enum.any?(checklists, &(&1.how_often == :after_activity)) do
      EquipmentUsage
      |> join(:inner, [u], a in assoc(u, :activity))
      |> where([u, a], u.equipment_item_id in ^item_ids and not is_nil(a.finished_at))
      |> select([u, a], {u.equipment_item_id, a.finished_at})
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    else
      %{}
    end
  end

  @doc """
  The soonest due item of a checklist's, the first A to Z of those due the same day:
  `{due, item}`, or nil with nothing due.
  """
  def soonest(%{items: items}) do
    items
    |> Enum.filter(& &1.due)
    |> Enum.min_by(& &1.due, Date, fn -> nil end)
    |> then(&(&1 && {&1.due, &1.item}))
  end

  @doc "`item`'s due day on a checklist's entry, or nil."
  def due_for(%{items: items}, item),
    do: Enum.find_value(items, &(&1.item.id == item.id && &1.due))

  @doc """
  What's due now for `member` (R10, R43): each item due today or before, on a checklist
  whose Who includes them, soonest first, then by checklist and its items A to Z, as
  `%{checklist:, item:, due:}`.
  """
  def due_now_for(%Team{} = team, %Member{} = member, now) do
    checklists = for_member(team, member)
    today = Service.Period.today(now, team.timezone)
    due = load(team, checklists, now)

    checklists
    |> Enum.flat_map(fn c -> Enum.map(due[c.id].items, &Map.put(&1, :checklist, c)) end)
    |> Enum.filter(&(&1.due && not Date.after?(&1.due, today)))
    |> Enum.sort_by(&due_order/1)
  end

  defp due_order(entry),
    do: {Date.to_gregorian_days(entry.due), String.downcase(entry.checklist.name)}

  defp for_member(team, member) do
    groups = member_group_ids(member)
    team |> Checklist.get_all() |> Enum.filter(&for_member?(&1, groups))
  end

  defp member_group_ids(member) do
    GroupMember
    |> where([gm], gm.member_id == ^member.id)
    |> select([gm], gm.group_id)
    |> Repo.all()
    |> MapSet.new()
  end

  defp for_member?(%Checklist{everyone: true}, _groups), do: true
  defp for_member?(%Checklist{group_id: nil}, _groups), do: false
  defp for_member?(%Checklist{group_id: id}, groups), do: MapSet.member?(groups, id)
end
