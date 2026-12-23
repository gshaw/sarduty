defmodule App.Operation.MatchOffCall do
  @moduledoc """
  Makes a member's off call times here and in D4H the same (#1267), for a team that has on
  call in D4H. `App.Operation.MatchOffCall.Plan` decides, and this reads, saves, and sends.

  `save/5` is how every change here to off call time or an away period is made, and
  `save_time/5` how one to a time already here is. `all/3` is the sync's, which compares every member and calls D4H only for one who differs.

  Both do one member at a time, under that member's lock, in one order: read their list in
  D4H, take its changes, save, send, and read again after each write. It is the only lock
  taken here, and nothing waits for a second one while holding it, so a save, the 10 minute
  sync, the nightly refresh, and turning On call on can't wait on each other in a circle.
  Nobody waits for a team's sync either, only for one member's part of it.

  With D4H down the save happens all the same, pages say D4H doesn't have it, and a later
  sync sends it.
  """

  import Ecto.Query

  alias App.Accounts.User
  alias App.Adapter.D4H
  alias App.Lock
  alias App.Model.ChangeSet
  alias App.Model.ChangeSetRow
  alias App.Model.D4HOffCallList
  alias App.Model.D4HOffCallTime
  alias App.Model.Member
  alias App.Model.MemberAwayPeriod
  alias App.Model.OffCallTime
  alias App.Model.OnCall
  alias App.Model.Team
  alias App.Operation.ApplyChangeSet
  alias App.Operation.MatchOffCall.Plan
  alias App.Operation.MatchOffCall.Waiting
  alias App.Repo
  alias Service.Spans

  require Logger

  @doc "What to change here and what to send for one member: see `Plan.build/2`."
  defdelegate plan(state, now), to: Plan, as: :build

  @doc "What pages say D4H does not have yet, or still has: see `Waiting.build/6`."
  defdelegate waiting(team, member, times, periods, last, now), to: Waiting, as: :build

  @doc """
  Runs `fun`, which saves a person's change to one member's off call time or away periods,
  and returns what it returns. `fun` gets the team and the member as they are now, after
  D4H's changes were taken, and does its writes in one transaction. It returns
  `{:ok, _saved}`, or anything else to send nothing. `:gone` when the team has no such
  member. Never call it inside a transaction (App.Lock).
  """
  def save(%Team{} = team, member_id, %User{} = user, now, fun) when is_function(fun, 2),
    do: locked(team, member_id, &read_and_save(&1, &2, user, now, fun))

  @doc """
  `save/5` for a change to one time, which `fun` gets third, as it was before D4H's changes
  were taken. `:gone` when the team has no such time, as when someone here deleted it while
  this waited for the lock.
  """
  def save_time(%Team{} = team, id, %User{} = user, now, fun) when is_function(fun, 3) do
    if time = OffCallTime.find(team, id),
      do: locked(team, time.member_id, &change_time(&1, &2, id, user, now, fun)),
      else: :gone
  end

  defp change_time(team, member, id, user, now, fun) do
    if time = OffCallTime.find(team, id),
      do: read_and_save(team, member, user, now, &fun.(&1, &2, time)),
      else: :gone
  end

  defp read_and_save(team, member, user, now, fun) do
    read = read_for_save(team, member, now)
    result = fun.(team, member)
    if read == :ok and match?({:ok, _saved}, result), do: send_missing(team, member, user, now)
    result
  end

  @doc """
  Compares every member of the team, and matches each one who differs. `duties` is D4H's
  list for the team, or nil when it has not moved since it was last read. Only the
  member's own list, read again under their lock, is ever saved. Without the team's
  switch on it takes what D4H has and sends nothing, for the read before the switch turns
  on. An answer D4H doesn't give raises, and the next sync does it again.
  """
  def all(%Team{} = team, duties, now) do
    by_member = duties && Enum.group_by(duties, & &1.d4h_member_id)

    team
    |> states(now)
    |> Enum.filter(&differs?(&1, by_member, now))
    |> Enum.reduce_while(:ok, fn state, :ok ->
      case locked(team, state.member.id, &match(&1, &2, now)) do
        # The same answer for every member.
        no when no in [:off, :refused] -> {:halt, :ok}
        _done -> {:cont, :ok}
      end
    end)
  end

  defp match(team, member, now) do
    case read(team, member, now) do
      :ok -> send_missing(team, member, nil, now)
      no -> no
    end
  end

  # The team and the member as they are now: a sync, or a form left open, has them from
  # before the wait.
  defp locked(team, member_id, fun) do
    Lock.run("off_call:#{member_id}", fn ->
      team = Team.get!(team.id)
      if member = Member.find(team, member_id), do: fun.(team, member), else: :gone
    end)
  end

  ## Reading D4H

  # A person's change is saved whatever D4H does.
  defp read_for_save(team, member, now) do
    if Team.on_call_in_d4h?(team), do: read(team, member, now), else: :no_copy
  rescue
    error in [D4H.Error, Req.TransportError] ->
      Logger.warning("Off call list not read for a save: #{Exception.message(error)}")
      :unread
  end

  # Reads the member's list and takes what D4H changed.
  defp read(team, member, now) do
    case fetch(team, member, now) do
      {:ok, duties} ->
        take(team, member, duties, last_row_id(member), now)

      :off ->
        set_d4h_on_call(team, false)
        :off

      {:refused, _error} ->
        Logger.warning("D4H refused team #{team.id}'s key a member's off call times")
        :refused
    end
  end

  defp fetch(team, member, now),
    do:
      team
      |> D4H.build_context_from_team()
      |> D4H.fetch_member_duties(member.d4h_member_id, now)

  defp last_row_id(member) do
    ChangeSetRow
    |> where([r], r.team_id == ^member.team_id and r.member_id == ^member.id)
    |> where([r], r.action in [:add_off_call, :add_on_call])
    |> Repo.aggregate(:max, :id) || 0
  end

  # `row_id` is the newest of SAR Duty's own writes that D4H's answer can hold.
  defp take(team, member, duties, row_id, now) do
    Repo.transaction(fn ->
      state = team |> state(member, now) |> Map.merge(%{duties: duties})
      state = %{state | sent: Enum.reject(state.sent, fn {_type, _span, id} -> id > row_id end)}
      plan = build(state, now)
      save_plan(plan, team, member)
      save_list(state.last, team, member, duties, row_id, now)
      if settled?(team, plan), do: forget_removed(member)
    end)

    :ok
  end

  defp save_plan(plan, team, member) do
    Enum.each(plan.delete, &Repo.delete!/1)

    for {time, changes} <- plan.update,
        do: time |> Ecto.Changeset.change(changes) |> Repo.update!()

    for time <- plan.insert do
      fields =
        Map.take(
          time,
          ~w(type starts_at ends_at note d4h_repeat_id created_by_user_id changed_at)a
        )

      %OffCallTime{team_id: team.id, member_id: member.id} |> struct!(fields) |> Repo.insert!()
    end
  end

  defp save_list(last, team, member, duties, row_id, now) do
    now = DateTime.truncate(now, :second)

    (last || %D4HOffCallList{team_id: team.id, member_id: member.id, times: []})
    |> Ecto.Changeset.change(
      # A sync can have started before the save that read the list last.
      read_at: if(last, do: Enum.max([last.read_at, now], DateTime), else: now),
      last_row_id: row_id,
      interrupted: false
    )
    |> Ecto.Changeset.put_embed(:times, Enum.map(duties, &D4HOffCallTime.build/1))
    |> Repo.insert_or_update!()
  end

  # Once D4H matches, no contest needs the date of a time removed here.
  defp settled?(team, plan), do: Team.on_call_in_d4h?(team) and plan.off == [] and plan.on == []

  defp forget_removed(member) do
    OffCallTime
    |> where([t], t.member_id == ^member.id and not is_nil(t.removed_at))
    |> Repo.delete_all()
  end

  @doc """
  Keeps whether D4H has on call on for the team, in `d4h_on_call`. Once it is off, a time
  missing from D4H is not one that someone deleted, until D4H is next read.
  """
  def set_d4h_on_call(%Team{d4h_on_call: answer} = team, answer), do: team

  def set_d4h_on_call(%Team{} = team, answer) when is_boolean(answer) do
    Logger.info("D4H on call #{if answer, do: "on", else: "off"} for team #{team.id}")
    if not answer, do: D4HOffCallList.interrupt(team)
    team |> Ecto.Changeset.change(d4h_on_call: answer) |> Repo.update!()
  end

  ## Sending

  # Off call first, so a time that moved never leaves a gap to be paged in.
  defp send_missing(team, member, user, now) do
    plan = team |> state(member, now) |> build(now)
    spans = Enum.map(plan.off, &{:off, &1}) ++ Enum.map(plan.on, &{:on, &1})

    cond do
      spans == [] -> settle(team, member, plan)
      not Team.d4h_can?(team, :on_call) -> :ok
      true -> send_spans(team, member, user, spans, now)
    end
  end

  defp settle(team, member, plan) do
    if settled?(team, plan), do: forget_removed(member)
    :ok
  end

  defp send_spans(team, member, user, spans, now) do
    change_set =
      ChangeSet.propose!(
        %ChangeSet{
          team_id: team.id,
          source: :on_call,
          proposed_by_user_id: user && user.id,
          summary: "Off call time"
        },
        Enum.map(spans, &row(member, &1))
      )

    [%{id: first_id} | _rest] = change_set.rows

    before = fn row ->
      # A team admin can turn On call off between two writes.
      team = Team.get!(team.id)

      cond do
        not Team.on_call_in_d4h?(team) -> {:skipped, "On call was turned off."}
        row.id == first_id -> :ok
        true -> still_due(team, member, row, now)
      end
    end

    {:ok, rows} = ApplyChangeSet.call(team, change_set, user, DateTime.utc_now(), before: before)
    # A write D4H may have made without answering explains the next read, so what D4H had
    # last time stays as it was before it.
    if Enum.all?(rows, &(&1.status != :failed)),
      do: read_again(team, member, List.last(rows).id, now)

    :ok
  end

  defp row(member, {type, span}) do
    {starts_at, ends_at} = Spans.times(span)

    %ChangeSetRow{
      member_id: member.id,
      action: if(type == :off, do: :add_off_call, else: :add_on_call),
      new_value: %{
        "d4h_member_id" => member.d4h_member_id,
        "starts_at" => DateTime.to_iso8601(starts_at),
        "ends_at" => DateTime.to_iso8601(ends_at)
      }
    }
  end

  # The list as the write before this one left it. Someone may have changed it in D4H
  # since, and then a stretch no longer missing isn't sent.
  defp still_due(team, member, row, now) do
    case read_again(team, member, row.id - 1, now) do
      :ok ->
        plan = team |> state(member, now) |> build(now)
        {type, span, _id} = sent_span(row)
        due = if type == :off, do: plan.off, else: plan.on

        if Spans.subtract([span], due) == [],
          do: :ok,
          else: {:skipped, "The off call times changed first."}

      :unread ->
        {:skipped, "Their list could not be read again, so this was not sent."}
    end
  end

  defp read_again(team, member, row_id, now) do
    case fetch(team, member, now) do
      {:ok, duties} -> take(team, member, duties, row_id, now)
      _no -> :unread
    end
  rescue
    error in [D4H.Error, Req.TransportError] ->
      Logger.warning("Off call list not read after a write: #{Exception.message(error)}")
      :unread
  end

  ## What a plan is made from

  defp build(state, now) do
    sent = Enum.map(state.sent, fn {type, span, _id} -> {type, span} end)
    Plan.build(%{state | sent: sent}, now)
  end

  # Whether to read the member's list: D4H's is not what it was, or something here is not
  # in D4H, or a time removed here can go, or one changed here is newer than the last read:
  # left so, that change would look later than one made in D4H long after.
  defp differs?(state, by_member, now) do
    duties = by_member && Map.get(by_member, state.member.d4h_member_id, [])

    if duties != nil and not Plan.same_list?(duties, state.last, now),
      do: true,
      else: state.copy? and unsettled?(state, build(state, now))
  end

  defp unsettled?(%{last: %{interrupted: true}}, _plan), do: true

  defp unsettled?(state, %{off: [], on: []}) do
    Enum.any?(state.times, &(&1.removed_at || D4HOffCallList.changed_since?(state.last, &1)))
  end

  defp unsettled?(state, _sends), do: state.can_send?

  defp state(team, member, now) do
    times = team |> OffCallTime.kept_query(now) |> where(member_id: ^member.id) |> Repo.all()
    sent = member |> sent_query() |> Repo.all() |> Enum.map(&sent_span/1)

    state(team, member, now, %{
      times: times,
      aways: MemberAwayPeriod.for_member(member),
      last: D4HOffCallList.for_member(team, member),
      sent: sent
    })
  end

  defp state(team, member, now, kept) do
    copy? = Team.on_call_in_d4h?(team)

    Map.merge(kept, %{
      member: member,
      duties: nil,
      copy?: copy?,
      can_send?: Team.d4h_can?(team, :on_call),
      send?: copy? and OnCall.can_have?(team, member, now),
      timezone: team.timezone
    })
  end

  # Every member, in five queries.
  defp states(team, now) do
    kept = kept_by_member(team, now)

    for %{id: id} = member <- members(team) do
      state(team, member, now, %{
        times: Map.get(kept.times, id, []),
        aways: Map.get(kept.aways, id, []),
        last: kept.lists[id],
        sent: Map.get(kept.sent, id, [])
      })
    end
  end

  defp members(team),
    do: Member |> where([m], m.team_id == ^team.id) |> order_by([m], asc: m.id) |> Repo.all()

  defp kept_by_member(team, now) do
    times = team |> OffCallTime.kept_query(now) |> Repo.all()
    aways = MemberAwayPeriod.get_all_for_team(team.id)
    sent = team |> sent_query() |> Repo.all()

    %{
      times: Enum.group_by(times, & &1.member_id),
      aways: Enum.group_by(aways, & &1.member_id),
      lists: D4HOffCallList.by_member(team),
      sent: Enum.group_by(sent, & &1.member_id, &sent_span/1)
    }
  end

  # SAR Duty's own writes since D4H was last read. A row that failed counts too, since D4H
  # can make a change and never answer, and so does one a crash left proposed.
  defp sent_query(%Member{} = member),
    do:
      sent_query(
        where(ChangeSetRow, [r], r.team_id == ^member.team_id and r.member_id == ^member.id)
      )

  defp sent_query(%Team{} = team),
    do: sent_query(where(ChangeSetRow, [r], r.team_id == ^team.id))

  defp sent_query(%Ecto.Query{} = rows) do
    rows
    |> join(:left, [r], l in D4HOffCallList, on: l.member_id == r.member_id)
    |> where([r, l], r.action in [:add_off_call, :add_on_call] and r.status != :skipped)
    |> where([r, l], is_nil(l.id) or r.id > l.last_row_id)
    |> order_by([r], asc: r.id)
  end

  defp sent_span(%ChangeSetRow{action: action, new_value: new_value, id: id}) do
    span =
      Spans.span(%{
        starts_at: D4H.Parse.datetime(new_value["starts_at"]),
        ends_at: D4H.Parse.datetime(new_value["ends_at"])
      })

    {if(action == :add_off_call, do: :off, else: :on), span, id}
  end
end
