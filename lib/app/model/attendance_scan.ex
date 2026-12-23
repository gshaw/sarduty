defmodule App.Model.AttendanceScan do
  use App, :model

  alias App.Accounts.User
  alias App.Model.Activity
  alias App.Model.AttendanceScan
  alias App.Model.Member
  alias App.Model.Team
  alias App.Repo

  # A member arriving at or leaving an activity, recorded on the Take attendance page from
  # their ID card (`method` "card") or picked by name ("name"). `recorded_by_user` took
  # it, and `recorded_by_member` is that user's member on the team, when they log in as
  # one; scans from attendance links before #475 have neither. Scans stay in SAR Duty
  # until a team admin sends the attendance to D4H.
  schema "attendance_scans" do
    belongs_to :team, Team
    belongs_to :activity, Activity
    belongs_to :member, Member
    belongs_to :recorded_by_user, User
    belongs_to :recorded_by_member, Member
    field :kind, :string
    field :method, :string
    field :scanned_at, :utc_datetime_usec
    field :override_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec)
  end

  @doc "The time the scan stands for: the time typed in the time box, or when it happened."
  def time(%AttendanceScan{override_at: nil, scanned_at: scanned_at}), do: scanned_at
  def time(%AttendanceScan{override_at: override_at}), do: override_at

  def insert!(%AttendanceScan{kind: kind} = scan) when kind in ["arrived", "left"] do
    scan = Repo.insert!(scan)
    broadcast(scan.team_id, scan.activity_id)
    scan
  end

  @doc "Deletes one of the activity's scans. A scan id from another activity does nothing."
  def delete(%Activity{} = activity, scan_id) do
    {count, _} =
      AttendanceScan
      |> where([s], s.id == ^scan_id and s.activity_id == ^activity.id)
      |> where([s], s.team_id == ^activity.team_id)
      |> Repo.delete_all()

    if count > 0, do: broadcast(activity.team_id, activity.id)
    count
  end

  @doc "The activity's scans, oldest first, with their members and who recorded them."
  def get_all(%Activity{} = activity) do
    AttendanceScan
    |> where([s], s.activity_id == ^activity.id and s.team_id == ^activity.team_id)
    |> join(:inner, [s], m in assoc(s, :member))
    |> where([s, m], m.team_id == ^activity.team_id)
    |> order_by([s], asc: s.scanned_at, asc: s.id)
    |> preload([:member, :recorded_by_user, :recorded_by_member])
    |> Repo.all()
  end

  @doc """
  Whether anyone has scanned at the activity, so Send attendance has something to send
  (#766). The same scans Needs attention's Attendance to send counts.
  """
  def any?(%Activity{} = activity) do
    AttendanceScan
    |> where([s], s.activity_id == ^activity.id and s.team_id == ^activity.team_id)
    |> Repo.exists?()
  end

  @doc """
  The team's scans waiting to be sent (#475): since their activity's attendance was last
  sent (Activity.mark_attendance_sent/2), or it never was. None on a deleted
  activity. Joins the activity as `:activity`.
  """
  def not_sent(team_id) do
    AttendanceScan
    |> join(:inner, [s], a in assoc(s, :activity), as: :activity)
    |> where([s, activity: a], s.team_id == ^team_id and a.team_id == ^team_id)
    |> where([activity: a], is_nil(a.deleted_at))
    |> where(
      [s, activity: a],
      is_nil(a.attendance_sent_at) or s.inserted_at > a.attendance_sent_at
    )
  end

  @doc """
  The members with scans not sent for the activity, by their latest one:
  `%{here: n, left: n, finished?: boolean, sent_before?: boolean}`, or nil with none
  or on a published activity, whose attendance is final.
  `finished?` is the activity's, by `now`. Until a first send, D4H's attending rows are
  only sign-ups, or marked there by hand, so `sent_before?` says whether they are attendance.
  """
  def not_sent_counts(%Activity{} = activity, now) do
    kinds = not_sent_kinds(activity)

    if kinds != [] and not Activity.locked?(activity),
      do: %{
        here: Enum.count(kinds, &(&1 == "arrived")),
        left: Enum.count(kinds, &(&1 == "left")),
        finished?: Activity.state(activity, now) == :finished,
        sent_before?: activity.attendance_sent_at != nil
      }
  end

  @doc """
  Each member's latest kind of scan not sent, on a published activity too: what a delete
  loses, since a team that keeps its records here can unpublish it and send them.
  """
  def not_sent_kinds(%Activity{} = activity) do
    activity.team_id
    |> not_sent()
    |> where([s], s.activity_id == ^activity.id)
    |> distinct([s], s.member_id)
    |> order_by([s], asc: s.member_id, desc: s.scanned_at, desc: s.id)
    |> select([s], s.kind)
    |> Repo.all()
  end

  @doc "The topic Take attendance listens on to hear about an activity's scans."
  def topic(activity_id), do: "attendance_scans:#{activity_id}"

  # Every door hears a scan, its own too; the activity's other pages hear it as a change.
  defp broadcast(team_id, activity_id) do
    Phoenix.PubSub.broadcast(App.PubSub, topic(activity_id), :attendance_scans_changed)
    Activity.changed(team_id, activity_id)
  end
end
