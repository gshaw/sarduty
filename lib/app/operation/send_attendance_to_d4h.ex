defmodule App.Operation.SendAttendanceToD4H do
  import Ecto.Query

  alias App.Accounts.User
  alias App.Adapter.D4H
  alias App.Model.Activity
  alias App.Model.AttendanceScan
  alias App.Model.ChangeSet
  alias App.Model.ChangeSetRow
  alias App.Model.Member
  alias App.Model.NoShow
  alias App.Model.Team
  alias App.Operation.ApplyChangeSet
  alias App.Operation.BuildAttendanceTimes
  alias App.Repo

  # Sends the door's attendance to D4H. `preview` reads the activity's D4H attendance
  # and plans the changes for a team admin to review; `call` reads it again, plans
  # again, and sends the changes the admin kept as a change set (#174). Planning from a
  # fresh read matters: D4H accepts a second row for a member and counts their hours
  # twice, so a member with a row is always changed, never added. Writes don't retry; a person is watching
  # and can send again, which plans from what D4H has by then.

  @doc """
  The changes to make, one per member, from the door's `times` and D4H's attendance
  `rows` now. `members` are the team's members, to match D4H's rows to. Each change is
  a map with `:key`, `:member`, `:action`, `:d4h_attendance_id`, `:arrived_at`,
  `:left_at`, `:status` (D4H's now, or nil), `:selected` (whether it starts checked),
  and `:notes`. One with a time outside the activity's days starts unchecked. Actions:

  - `:update`: mark the member's row attending with the door's times.
  - `:create`: add a row for a member D4H has none for, as a walk-in.
  - `:absent`: mark a member who signed up (attending) or never replied (requested) and
    has no scans absent, checked, with a note: D4H's attending also means marked there
    by hand. Only a sign-up is a no-show (`no_show?/1`); a member who never replied never
    said they'd come (#649). With no scans at all the door wasn't used, so nobody is
    offered.
  - `:unchanged`: D4H already has these times.
  - `:blocked`: the times can't be sent until they're fixed at the door.

  `left_out` are the ids of members a team admin changed by hand since their last scan
  (left_out/2): the review never offers to undo that (#766).
  """
  def plan(times, rows, members, left_out \\ MapSet.new())

  def plan([], _rows, _members, _left_out), do: []

  def plan(times, rows, members, left_out) do
    times
    |> plan_times(rows, members)
    |> Enum.reject(&MapSet.member?(left_out, &1.member.id))
  end

  @doc """
  The members the review leaves out (#766): changed on the Members tab, or added after
  the start, with no scan since. `changed` maps a member's id to their latest change by
  hand, and `scans` are the activity's scans. Pure.
  """
  def left_out(changed, scans) do
    last_scan =
      scans
      |> Enum.group_by(& &1.member_id, & &1.scanned_at)
      |> Map.new(fn {id, at} -> {id, Enum.max(at, DateTime)} end)

    for {member_id, changed_at} <- changed,
        not scanned_since?(last_scan[member_id], changed_at),
        into: MapSet.new(),
        do: member_id
  end

  defp scanned_since?(nil, _changed_at), do: false
  defp scanned_since?(scanned_at, changed_at), do: DateTime.after?(scanned_at, changed_at)

  @doc """
  Each member's latest change by hand on the activity, `%{member_id => applied_at}`: a
  change on the Members tab, or an add after the start, which is attended (#766).
  """
  def changed_by_hand(%Activity{} = activity) do
    ChangeSetRow
    |> join(:inner, [r], c in assoc(r, :change_set))
    |> where([r, c], c.activity_id == ^activity.id and c.team_id == ^activity.team_id)
    |> where([r, c], r.status == :applied and c.source in [:change_attendance, :invite])
    |> select([r, c], {r.member_id, r.new_value, r.applied_at, c.source})
    |> Repo.all()
    |> Enum.filter(fn {_id, new, _at, source} ->
      source == :change_attendance or new["status"] == "ATTENDING"
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 2))
    |> Map.new(fn {id, at} -> {id, Enum.max(at, DateTime)} end)
  end

  defp plan_times(times, rows, members) do
    rows_by_d4h_member_id = rows |> Enum.reverse() |> Map.new(&{&1.d4h_member_id, &1})

    scanned = Enum.map(times, &plan_scanned(&1, row_for(rows_by_d4h_member_id, &1.member)))
    scanned_d4h_ids = MapSet.new(times, & &1.member.d4h_member_id)

    not_scanned =
      rows_by_d4h_member_id
      |> Map.drop(MapSet.to_list(scanned_d4h_ids))
      |> Map.values()
      |> plan_not_scanned(members)

    Enum.sort_by(scanned ++ not_scanned, &sort_key/1)
  end

  defp row_for(rows_by_d4h_member_id, member), do: rows_by_d4h_member_id[member.d4h_member_id]

  defp plan_not_scanned(rows, members) do
    members_by_d4h_id = Map.new(members, &{&1.d4h_member_id, &1})

    for row <- rows,
        note = absent_note(row.status),
        member <- List.wrap(members_by_d4h_id[row.d4h_member_id]) do
      change(member, :absent, row, selected: true, notes: [note])
    end
  end

  defp absent_note("attending"), do: :signed_up_without_scan
  defp absent_note("requested"), do: :no_reply_without_scan
  defp absent_note(_status), do: nil

  defp sort_key(change), do: {action_order(change.action), String.downcase(change.member.name)}

  defp plan_scanned(time, row) do
    times = [arrived_at: time.arrived_at, left_at: time.left_at, notes: time.notes]
    selected = :outside_days not in time.notes

    cond do
      not BuildAttendanceTimes.sendable?(time) ->
        change(time.member, :blocked, row, [selected: false] ++ times)

      row == nil ->
        change(time.member, :create, nil, [selected: selected] ++ times)

      row.status == "attending" and same_minute?(row.started_at, time.arrived_at) and
          same_minute?(row.finished_at, time.left_at) ->
        change(time.member, :unchanged, row, [selected: false] ++ times)

      true ->
        change(time.member, :update, row, [selected: selected] ++ times)
    end
  end

  defp change(member, action, row, opts) do
    %{
      key: "member-#{member.id}",
      member: member,
      action: action,
      d4h_attendance_id: row && row.d4h_attendance_id,
      status: row && row.status,
      arrived_at: opts[:arrived_at],
      left_at: opts[:left_at],
      selected: Keyword.fetch!(opts, :selected),
      notes: opts[:notes] || []
    }
  end

  defp same_minute?(nil, _time), do: false
  defp same_minute?(d4h_time, time), do: abs(DateTime.diff(d4h_time, time, :second)) < 60

  defp action_order(:blocked), do: 0
  defp action_order(:update), do: 1
  defp action_order(:create), do: 2
  defp action_order(:absent), do: 3
  defp action_order(:unchanged), do: 4

  @doc "Whether a change marks a member who signed up and didn't come."
  def no_show?(%{action: :absent, status: "attending"}), do: true
  def no_show?(_change), do: false

  @doc "Whether a change writes to D4H when it's kept."
  def sendable?(%{action: action}), do: action in [:update, :create, :absent]

  @doc "Whether a plan leaves nothing to send or fix: D4H has every member's times."
  def up_to_date?(changes), do: Enum.all?(changes, &(&1.action == :unchanged))

  @doc """
  Whether a send finished the review it came from: every change sent went through, and
  none waits on times to fix. Changes the team admin unchecked stay unsent on purpose.
  """
  def finished?(changes, results) do
    Enum.all?(results, &match?({_change, :ok}, &1)) and
      not Enum.any?(changes, &(&1.action == :blocked))
  end

  @doc """
  Reads D4H and plans. `{:ok, %{published: boolean, changes: [change]}}`, or
  `{:error, %D4H.Error{}}` when D4H can't be read, `{:error, :no_team_key}`, or
  `{:error, :deleted}` for an activity deleted in D4H.
  """
  def preview(%Team{}, %Activity{deleted_at: %DateTime{}}), do: {:error, :deleted}
  def preview(%Team{d4h_access_key: nil}, %Activity{}), do: {:error, :no_team_key}

  def preview(%Team{} = team, %Activity{team_id: team_id} = activity)
      when team_id == team.id do
    d4h = D4H.build_context_from_team(team)

    with {:ok, published} <-
           D4H.fetch_activity_published(d4h, activity.d4h_activity_id, activity.activity_kind),
         {:ok, rows} <- D4H.fetch_attendance_infos(d4h, activity.d4h_activity_id) do
      scans = AttendanceScan.get_all(activity)
      times = BuildAttendanceTimes.call(activity, scans, team.timezone)
      left_out = left_out(changed_by_hand(activity), scans)
      changes = plan(times, rows, Member.get_all(team.id), left_out)
      {:ok, %{published: published, changes: changes}}
    end
  end

  @doc """
  A team admin's review at `now`: `preview/2`, and when it leaves nothing to send or fix,
  the attendance counts as sent as of `now` (Activity.mark_attendance_sent/2), so Needs
  attention stops listing it. A published activity takes no send, so its scans stay not
  sent. Take `now` before the review reads anything, so a scan
  during the read waits for the next one.
  """
  def review(%Team{} = team, %Activity{} = activity, now) do
    with {:ok, %{published: published, changes: changes}} = review <- preview(team, activity) do
      if not published and up_to_date?(changes), do: Activity.mark_attendance_sent(activity, now)
      review
    end
  end

  @doc """
  Makes the kept changes, named by `keys`, from a fresh plan, as a change set applied
  by `user`. `reviewed` is the review the team admin chose them in: `:at`, its time, and
  its `:changes`. Once the send finishes it (`finished?/2`), the attendance counts as sent
  as of then, so a scan since, which the admin never saw, stays in Needs attention.
  `{:ok, results}` with `{change, :ok | {:error, message}}` for each change sent;
  `{:error, :not_reviewed}`, sending none, when one now has a time outside the activity's
  days that the review didn't show; `{:error, :published}` when D4H has published the
  activity; otherwise the error from `preview/2`.
  """
  def call(%Team{} = team, %Activity{} = activity, %User{} = user, keys, reviewed, now) do
    keys = MapSet.new(keys)

    case preview(team, activity) do
      {:ok, %{published: false, changes: changes}} ->
        kept = for change <- changes, sendable?(change), change.key in keys, do: change

        if Enum.all?(kept, &reviewed?(&1, reviewed.changes)),
          do: send_kept(team, activity, user, kept, changes, reviewed.at, now),
          else: {:error, :not_reviewed}

      {:ok, %{published: true}} ->
        {:error, :published}

      error ->
        error
    end
  end

  defp reviewed?(change, reviewed) do
    :outside_days not in change.notes or
      Enum.any?(reviewed, &(times(&1) == times(change)))
  end

  defp times(change), do: Map.take(change, [:key, :arrived_at, :left_at])

  defp send_kept(team, activity, user, kept, changes, reviewed_at, now) do
    result = apply_changes(team, activity, user, kept, now)
    mark_sent(result, activity, changes, reviewed_at)
    Activity.changed(activity)
    result
  end

  defp mark_sent({:ok, results}, activity, changes, reviewed_at) do
    if finished?(changes, results), do: Activity.mark_attendance_sent(activity, reviewed_at)
  end

  defp mark_sent(_error, _activity, _changes, _reviewed_at), do: :ok

  defp apply_changes(_team, _activity, _user, [], _now), do: {:ok, []}

  defp apply_changes(team, activity, user, changes, now) do
    change_set =
      ChangeSet.propose!(
        %ChangeSet{
          team_id: team.id,
          source: :door,
          activity_id: activity.id,
          proposed_by_user_id: user.id
        },
        Enum.map(changes, &change_set_row(activity, &1))
      )

    with {:ok, rows} <- ApplyChangeSet.call(team, change_set, user, now) do
      {:ok, Enum.zip_with(changes, rows, &result(activity, &1, &2))}
    end
  end

  # Local attendance waits for the sync, so the send itself records a no-show, and
  # clears one when the member arrived late and was sent attended (#648).
  defp result(activity, change, %ChangeSetRow{status: :applied}) do
    cond do
      no_show?(change) -> NoShow.record!(activity, change.member)
      change.action in [:update, :create] -> NoShow.clear(activity.id, change.member.id)
      true -> :ok
    end

    {change, :ok}
  end

  defp result(_activity, change, %ChangeSetRow{error: error}), do: {change, {:error, error}}

  @doc "The change set row for a change."
  def change_set_row(activity, change) do
    row = %ChangeSetRow{member_id: change.member.id, reason: reason(change)}

    case change.action do
      :update ->
        %{
          row
          | action: :update_attendance,
            d4h_record_id: change.d4h_attendance_id,
            old_value: %{"status" => change.status},
            new_value: attending(change)
        }

      :create ->
        %{
          row
          | action: :create_attendance,
            new_value:
              change
              |> attending()
              |> Map.merge(%{
                "d4h_activity_id" => activity.d4h_activity_id,
                "d4h_member_id" => change.member.d4h_member_id
              })
        }

      :absent ->
        %{
          row
          | action: :update_attendance,
            d4h_record_id: change.d4h_attendance_id,
            old_value: %{"status" => change.status},
            new_value: %{"status" => "ABSENT"}
        }
    end
  end

  defp attending(change) do
    %{
      "status" => "ATTENDING",
      "starts_at" => ApplyChangeSet.iso(change.arrived_at),
      "ends_at" => ApplyChangeSet.iso(change.left_at)
    }
  end

  defp reason(%{action: :update}), do: "Arrived"
  defp reason(%{action: :create}), do: "Arrived, not signed up"
  defp reason(%{action: :absent, status: "requested"}), do: "No reply, did not arrive"
  defp reason(%{action: :absent}), do: "Signed up, did not arrive"
end
