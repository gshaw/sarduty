defmodule App.Operation.BuildAttendanceTimes do
  import Service.Convert, only: [local_date: 2]

  alias App.Accounts.User
  alias App.Model.Activity
  alias App.Model.AttendanceScan
  alias App.Model.Member

  # Turns the Take attendance scans into each member's arrival and departure. Pure: the caller
  # loads the scans.
  #
  # - The latest scan of each kind wins, so scanning again fixes a mistake.
  # - Arriving within 30 minutes of the start, early or late, counts as the start.
  #   Leaving within 30 minutes of the end, early or late, counts as the end. Anything
  #   further out keeps its own time: they came to set up, came late, left early, or
  #   stayed to pack.
  # - A missing arrival uses the start, and a missing departure the end, with a note.
  # - Leaving at or before arriving can't be sent: the times need fixing first.
  @grace_minutes 30

  def grace_minutes, do: @grace_minutes

  @doc """
  One map per member with a scan, ordered by name:
  `%{member: member, arrived_at: dt, left_at: dt, notes: [note], recorded_by: [name]}`.
  A note is `:no_arrival`, `:no_departure`, `:left_before_arriving`, or `:outside_days`
  (outside_days?/3, in the team's `timezone`). `recorded_by`
  names whoever recorded the scans the times come from, arrival first, without repeats.
  """
  def call(%Activity{} = activity, scans, timezone) do
    scans
    |> Enum.group_by(& &1.member_id)
    |> Enum.map(fn {_member_id, member_scans} -> build(activity, member_scans, timezone) end)
    |> Enum.sort_by(&String.downcase(&1.member.name))
  end

  defp build(activity, scans, timezone) do
    arrival = latest(scans, "arrived")
    departure = latest(scans, "left")

    {arrived_at, arrival_notes} =
      if arrival,
        do: {snap_arrival(activity, AttendanceScan.time(arrival)), []},
        else: {activity.started_at, [:no_arrival]}

    {left_at, departure_notes} =
      if departure,
        do: {snap_departure(activity, AttendanceScan.time(departure)), []},
        else: {activity.finished_at, [:no_departure]}

    %{
      member: hd(scans).member,
      arrived_at: truncate(arrived_at),
      left_at: truncate(left_at),
      notes:
        arrival_notes ++
          departure_notes ++ time_notes(activity, arrived_at, left_at, timezone),
      recorded_by:
        [arrival, departure]
        |> Enum.map(&recorder_name/1)
        |> Enum.uniq()
        |> Enum.reject(&is_nil/1)
    }
  end

  defp time_notes(activity, arrived_at, left_at, timezone) do
    checks = [
      left_before_arriving: DateTime.compare(left_at, arrived_at) != :gt,
      outside_days: Enum.any?([arrived_at, left_at], &outside_days?(activity, &1, timezone))
    ]

    for {note, true} <- checks, do: note
  end

  # The recorder's member name, or their email when they aren't a member, such as a SAR
  # Duty admin, as history names users. Scans from before #475 have no recorder.
  defp recorder_name(%AttendanceScan{recorded_by_member: %Member{name: name}}), do: name
  defp recorder_name(%AttendanceScan{recorded_by_user: %User{email: email}}), do: email
  defp recorder_name(_scan), do: nil

  defp latest(scans, kind) do
    scans
    |> Enum.filter(&(&1.kind == kind))
    |> Enum.max_by(&{DateTime.to_unix(&1.scanned_at, :microsecond), &1.id}, fn -> nil end)
  end

  defp snap_arrival(%Activity{started_at: started_at}, time), do: snap(time, started_at)
  defp snap_departure(%Activity{finished_at: finished_at}, time), do: snap(time, finished_at)

  defp snap(time, target) do
    if abs(DateTime.diff(time, target, :second)) <= @grace_minutes * 60,
      do: target,
      else: time
  end

  # D4H keeps whole minutes, so seconds would show as a change that isn't one.
  defp truncate(datetime),
    do: datetime |> DateTime.truncate(:second) |> Map.put(:second, 0)

  @doc """
  Whether `at` is on none of the activity's days, its start's to its finish's in `timezone`:
  most often a scan taken days later without setting the time.
  """
  def outside_days?(%Activity{started_at: started_at, finished_at: finished_at}, at, timezone) do
    day = local_date(at, timezone)

    Date.before?(day, local_date(started_at, timezone)) or
      Date.after?(day, local_date(finished_at, timezone))
  end

  @doc "Whether the times can go to D4H."
  def sendable?(%{notes: notes}), do: :left_before_arriving not in notes
end
