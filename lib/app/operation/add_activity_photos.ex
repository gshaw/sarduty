defmodule App.Operation.AddActivityPhotos do
  @moduledoc """
  Someone adds photos to an activity (#1032): a member who attended it, or a team
  admin. A team admin's are the team's at once. A member's wait until a team admin
  accepts them (App.Operation.AcceptActivityPhotos).

  On arrival each photo is read (Service.ActivityPhoto.prepare/1): location and camera
  data go, HEIC becomes JPEG, and three files are kept in the file store
  (App.Adapter.FileStore): the original at its full size, a copy to show, and one for
  tiles. The row names them and holds who added it. Nothing reaches the team's records.

  Every photo is one the team may post on its website and social media: `call/6` takes
  none without that said, so no photo needs a flag.

  `available?/1` is the one test of whether a team has activity photos at all, and
  `check/3` the one rule for who may add. Pages ask both, and `call/6` asks again.
  """

  alias App.Accounts.User
  alias App.Adapter.FileStore
  alias App.Model.Activity
  alias App.Model.ActivityPhoto
  alias App.Model.Attendance
  alias App.Model.Member
  alias App.Model.Team
  alias App.Repo
  alias Service.Format

  require Logger

  @doc """
  Whether the team has activity photos: Activity photos is on, and there is a file
  store. With no store there are no photos, no Add photos, and no count.
  """
  def available?(%Team{} = team), do: Team.activity_photos?(team) and FileStore.available?()

  @doc """
  Pure. Whether someone may add photos to the activity at `now`. `who` is
  `%{team_admin?:, attended?:}`, the second as Attendance.attended/2 counts it. `:ok`,
  or `{:error, reason}`: `:kind` for an activity with logged time
  (Activity.takes_photos?/1), `:deleted`, `:not_started`, or `:not_attended` for a
  member who did not attend. A team admin adds to any activity that takes photos, once
  it has started.
  """
  def check(activity, %{team_admin?: team_admin?, attended?: attended?}, %DateTime{} = now) do
    cond do
      not Activity.takes_photos?(activity) -> {:error, :kind}
      activity.deleted_at != nil -> {:error, :deleted}
      not Activity.started?(activity, now) -> {:error, :not_started}
      team_admin? or attended? -> :ok
      true -> {:error, :not_attended}
    end
  end

  @doc """
  Whether the person on a page may add photos to the activity now, for its Add photos
  action and its page. `who` is `%{team_admin?:, member:}`, the member they are or nil.
  The activity needs Activity.put_logged_minutes/1.
  """
  def may_add?(%Team{} = team, %Activity{} = activity, who, now),
    do: available?(team) and check(activity, attendance(activity, who, now), now) == :ok

  defp attendance(activity, %{team_admin?: team_admin?} = who, now) do
    attended? =
      case who do
        %{member: %Member{} = member} -> Attendance.attended?(activity, member, now)
        _no_member -> false
      end

    %{team_admin?: team_admin?, attended?: attended?}
  end

  @doc """
  Adds the photos at `paths`, files the page already holds, to the activity. `who` is
  `%{user:, member:, team_admin?:}`, and `may_post` whether they said the team may
  post them.

  `{:ok, %{added:, unread:, unsaved:, waiting?:}}`: counts of the photos added, the
  files SAR Duty could not read, and the ones the file store did not take, and whether
  the added ones wait for a team admin. `{:error, reason}` with nothing added:
  `check/3`'s reasons, `:off`, `:none` for no photo, `:too_many`, or `:may_post` when
  the team may not post them.
  """
  def call(%Team{} = team, %Activity{} = activity, %{user: %User{}} = who, paths, may_post, now)
      when is_list(paths) and is_boolean(may_post) do
    with :ok <- check_send(team, paths, may_post),
         :ok <- check(activity, attendance(activity, who, now), now) do
      row = row(activity, who, now)
      counts = paths |> Enum.map(&add(row, &1)) |> count()
      {:ok, Map.put(counts, :waiting?, row.status == :waiting)}
    end
  end

  # What every photo of the send has: its activity and who added it. A team admin's own
  # skip the wait: they are who would accept them.
  defp row(activity, %{user: user, member: member, team_admin?: team_admin?}, now) do
    photo = %ActivityPhoto{
      team_id: activity.team_id,
      activity_id: activity.id,
      member_id: member && member.id,
      added_by_user_id: user.id
    }

    if team_admin?,
      do: %{photo | status: :accepted, accepted_by_user_id: user.id, accepted_at: now},
      else: photo
  end

  defp check_send(team, paths, may_post) do
    cond do
      not available?(team) -> {:error, :off}
      paths == [] -> {:error, :none}
      not may_post -> {:error, :may_post}
      length(paths) > Service.ActivityPhoto.max_photos() -> {:error, :too_many}
      true -> :ok
    end
  end

  # One photo: its files first, then its row, so a row always has its files.
  defp add(row, path) do
    with {:ok, bytes} <- File.read(path),
         {:ok, files} <- Service.ActivityPhoto.prepare(bytes) do
      keep(
        %{row | file_token: FileStore.new_token(), width: files.width, height: files.height},
        files
      )
    else
      _unreadable -> :unread
    end
  end

  defp keep(photo, files) do
    with :ok <- put_files(photo, files),
         {:ok, _photo} <- Repo.insert(photo) do
      :added
    else
      error ->
        Logger.error("An activity photo did not save: #{inspect(error)}")
        for {_size, key} <- ActivityPhoto.keys(photo), do: FileStore.delete(key)
        :unsaved
    end
  end

  defp put_files(photo, files) do
    photo
    |> ActivityPhoto.keys()
    |> Enum.reduce_while(:ok, fn {size, key}, :ok ->
      case FileStore.put(key, Map.fetch!(files, size), "image/jpeg") do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp count(results) do
    counts = Enum.frequencies(results)
    %{added: counts[:added] || 0, unread: counts[:unread] || 0, unsaved: counts[:unsaved] || 0}
  end

  @doc """
  What the page says after `call/6`, as `{kind, text}`: "3 photos added." for a team
  admin, "3 photos added. A team admin checks them." for a member, and what was left
  out when some were not.
  """
  def result_text(%{added: added, unread: 0, unsaved: 0, waiting?: waiting?}),
    do: {:info, added |> added_text() |> with_check(added, waiting?)}

  def result_text(%{added: added, unread: unread, unsaved: unsaved}) do
    read =
      if unread > 0,
        do: [
          Format.count(unread,
            one: "SAR Duty cannot read %d photo. Select a JPEG.",
            many: "SAR Duty cannot read %d photos. Select JPEGs."
          )
        ],
        else: []

    saved =
      if unsaved > 0,
        do: [
          Format.count(unsaved,
            one: "%d photo did not save. Add it again.",
            many: "%d photos did not save. Add them again."
          )
        ],
        else: []

    {:error, Enum.join([added_text(added)] ++ read ++ saved, " ")}
  end

  defp with_check(text, _added, false), do: text
  defp with_check(text, 1, true), do: "#{text} A team admin checks it."
  defp with_check(text, _added, true), do: "#{text} A team admin checks them."

  defp added_text(0), do: "No photos added."

  defp added_text(added),
    do: Format.count(added, one: "%d photo added.", many: "%d photos added.")

  @doc "What the page says when `call/6` adds nothing."
  def error_text(:none), do: "Take a photo, or select some."
  def error_text(:may_post), do: "Check the box that lets the team post them."

  def error_text(:too_many),
    do: "Add up to #{Service.ActivityPhoto.max_photos()} photos at a time."

  def error_text(:not_attended), do: "Only members who attended add photos to an activity."
  def error_text(:not_started), do: "Photos open when the activity starts."
  def error_text(_reason), do: "This activity does not take photos."
end
