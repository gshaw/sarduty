defmodule App.Operation.RecordAttendanceScan do
  import Service.Convert, only: [local_date: 2]

  alias App.Model.Activity
  alias App.Model.AttendanceScan
  alias App.Model.Member
  alias App.Model.MemberCard
  alias App.Repo

  # Records a member arriving or leaving from the Take attendance page. The `door` is who
  # takes it: `%{activity:, user:, member:, team_admin?:}`, with the activity's team
  # loaded and `member` the user's own member on the team, or nil. `kind` is "arrived"
  # or "left", and `override` is the "HH:MM" typed in the time box, or "" for the moment
  # of the scan, which only stands until the activity finishes (needs_time?/2). Each
  # returns `{:ok, scan}` with the member, or `{:error, reason}`.

  @doc """
  From what the camera read on an ID card, or a code typed from one. `hosts` are the
  sites a card's QR code may link to.
  """
  def from_card(door, input, hosts, kind, override, now) do
    with :ok <- check_open(door, now),
         {:ok, card} <- find_card(input, hosts),
         :ok <- check_card(door.activity, card, now) do
      record(door, card.member, kind, "card", override, now)
    end
  end

  @doc "From a member picked by name, for someone without their ID card."
  def from_name(door, member_id, kind, override, now) do
    team_id = door.activity.team_id

    with :ok <- check_open(door, now),
         %Member{} = member <- Repo.get_by(Member, id: member_id, team_id: team_id) do
      record(door, member, kind, "name", override, now)
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc "Removes one of the activity's scans, while the door may take attendance."
  def undo(door, scan_id, now) do
    with :ok <- check_open(door, now) do
      AttendanceScan.delete(door.activity, scan_id)
      :ok
    end
  end

  @doc """
  `:ok` when the door may take attendance now (Activity.take_attendance?/3), otherwise
  `{:error, :not_yet}` before a member's window opens, or `{:error, :closed}`.
  """
  def check_open(%{activity: activity, team_admin?: team_admin?}, now) do
    {opens_at, _closes_at} = Activity.attendance_window(activity)

    cond do
      Activity.take_attendance?(activity, team_admin?, now) -> :ok
      not Activity.deleted?(activity) and DateTime.before?(now, opens_at) -> {:error, :not_yet}
      true -> {:error, :closed}
    end
  end

  @doc """
  Whether a scan needs a time typed: once the activity has finished, the moment of the scan
  says nothing about when the member came or went, and would overwrite good hours.
  """
  def needs_time?(%Activity{} = activity, now), do: Activity.state(activity, now) == :finished

  defp find_card(input, hosts) do
    case MemberCard.code_from_scan(input, hosts) do
      code when is_binary(code) ->
        case MemberCard.find_by_code(code) do
          %MemberCard{} = card -> {:ok, card}
          nil -> {:error, :not_found}
        end

      {:other_site, _host} ->
        {:error, :other_site}

      nil ->
        {:error, :not_found}
    end
  end

  defp check_card(activity, card, now) do
    if card.team_id == activity.team_id and card.member.team_id == activity.team_id do
      case MemberCard.status(card, now) do
        :active -> :ok
        :inactive -> {:error, :inactive}
        :revoked -> {:error, :revoked}
      end
    else
      {:error, :other_team}
    end
  end

  defp record(door, member, kind, method, override, now) do
    %{activity: activity, user: user} = door

    case override_at(override, activity, now, activity.team.timezone) do
      {:error, reason} ->
        {:error, reason}

      {:ok, override_at} ->
        scan =
          AttendanceScan.insert!(%AttendanceScan{
            team_id: activity.team_id,
            activity_id: activity.id,
            member_id: member.id,
            recorded_by_user_id: user.id,
            recorded_by_member_id: door.member && door.member.id,
            kind: kind,
            method: method,
            scanned_at: now,
            override_at: override_at
          })

        {:ok, %{scan | member: member}}
    end
  end

  @doc """
  The time typed in the time box, "HH:MM" in the team's time zone, as UTC. It goes on the
  date that puts it nearest the activity, so a catch-up the next morning lands on the
  activity's day, and a time after midnight lands on the right side of it. Between
  dates equally near, as on a multi-day activity, the one nearest `now` wins. `{:ok, nil}`
  when nothing was typed, `{:error, :time_needed}` for that when needs_time?/2, and
  `{:error, :bad_time}` when it isn't a time.
  """
  def override_at(text, %Activity{} = activity, now, timezone) do
    case String.trim(text || "") do
      "" ->
        if needs_time?(activity, now), do: {:error, :time_needed}, else: {:ok, nil}

      text ->
        case parse_time(text) do
          {:ok, time} -> {:ok, nearest(time, activity, now, timezone)}
          _ -> {:error, :bad_time}
        end
    end
  end

  defp nearest(time, activity, now, timezone) do
    first = activity.started_at |> local_date(timezone) |> Date.add(-1)
    last = activity.finished_at |> local_date(timezone) |> Date.add(1)
    dates = Date.range(first, last)

    dates
    |> Enum.map(&on_date(&1, time, timezone))
    |> Enum.min_by(&{distance(&1, activity), abs(DateTime.diff(&1, now))})
  end

  defp on_date(date, time, timezone) do
    case DateTime.new(date, time, timezone) do
      {:ok, local} -> to_utc(local)
      # A time skipped by a daylight saving change, or one that happens twice.
      {:gap, _before, after_gap} -> to_utc(after_gap)
      {:ambiguous, first, _second} -> to_utc(first)
    end
  end

  # Seconds from the activity's start-to-end window, 0 inside it.
  defp distance(at, %Activity{started_at: started_at, finished_at: finished_at}) do
    cond do
      DateTime.before?(at, started_at) -> DateTime.diff(started_at, at)
      DateTime.after?(at, finished_at) -> DateTime.diff(at, finished_at)
      true -> 0
    end
  end

  # Stored to the microsecond, like the moment of a scan.
  defp to_utc(local), do: %{DateTime.shift_zone!(local, "Etc/UTC") | microsecond: {0, 6}}

  defp parse_time(text) do
    case Regex.run(~r/^(\d{1,2}):?(\d{2})$/, text) do
      [_, hours, minutes] ->
        [hours, minutes]
        |> Enum.map(&String.to_integer/1)
        |> then(fn [h, m] -> Time.new(h, m, 0) end)

      nil ->
        :error
    end
  end
end
