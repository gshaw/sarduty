defmodule App.Operation.AddFiles do
  @moduledoc """
  Someone adds files to an activity (#1184): a member who attended it, or a team admin.
  The team sees each one as soon as it's added, unless a team admin added it Team
  admins only.

  Each file is read on arrival (Service.RecordFile.prepare/2): a photo loses its
  location and camera data and becomes three JPEGs, and a PDF is kept as it came with a
  picture of its first page. The files go in the file store first, then the row, so a
  row always has its files. Nothing reaches D4H.

  `check/2` is the one rule for who may add, and `may_add?/4` asks it for a person on a
  page. Pages ask it, and `call/6` asks again.
  """

  alias App.Accounts.User
  alias App.Adapter.FileStore
  alias App.Model.Activity
  alias App.Model.Attendance
  alias App.Model.Member
  alias App.Model.RecordFile
  alias App.Model.Team
  alias App.Repo
  alias Service.Format

  require Logger

  @doc """
  Pure. Whether someone may add files to the activity. `who` is
  `%{team_admin?:, attended?:}`, the second as Attendance.attended/2 counts it, so never
  true of a coming activity. `:ok`, or `{:error, reason}`: `:kind` for an activity with
  logged time (Activity.takes_files?/1), `:deleted` for one D4H has deleted, or
  `:not_attended`. A team admin adds to any activity that takes files, a coming one too.
  """
  def check(activity, %{team_admin?: team_admin?, attended?: attended?}) do
    cond do
      not Activity.takes_files?(activity) -> {:error, :kind}
      activity.deleted_at != nil -> {:error, :deleted}
      team_admin? or attended? -> :ok
      true -> {:error, :not_attended}
    end
  end

  @doc """
  Whether the person on a page may add files to the activity now, for its Add files
  action and its page. `who` is `%{team_admin?:, member:}`, the member they are or nil.
  The activity needs Activity.put_logged_minutes/1.
  """
  def may_add?(%Team{} = team, %Activity{} = activity, who, now),
    do: RecordFile.on?(team) and check(activity, attendance(activity, who, now)) == :ok

  defp attendance(activity, %{team_admin?: team_admin?} = who, now) do
    attended? =
      case who do
        %{member: %Member{} = member} -> Attendance.attended?(activity, member, now)
        _no_member -> false
      end

    %{team_admin?: team_admin?, attended?: attended?}
  end

  @doc """
  Adds `files`, each `%{path:, name:}` for a file the page already holds, to the
  activity. `who` is `%{user:, member:, team_admin?:}`. `admins_only?` sets Team admins
  only on every file, from a team admin only: a member's files are for every member.

  `{:ok, %{added:, unread:, unsaved:}}`: counts of the files added, those SAR Duty could
  not read, and those the file store did not take. `{:error, reason}` with nothing
  added: `check/2`'s reasons, `:off`, `:none` for no file, or `:too_many`.
  """
  def call(
        %Team{} = team,
        %Activity{} = activity,
        %{user: %User{}} = who,
        files,
        admins_only?,
        now
      )
      when is_list(files) and is_boolean(admins_only?) do
    with :ok <- check_send(team, files),
         :ok <- check(activity, attendance(activity, who, now)) do
      row = row(activity, who, admins_only? and who.team_admin?)
      {:ok, files |> Enum.map(&add(row, &1)) |> count()}
    end
  end

  defp row(activity, %{user: user, member: member}, admins_only?) do
    %RecordFile{
      team_id: activity.team_id,
      activity_id: activity.id,
      member_id: member && member.id,
      added_by_user_id: user.id,
      admins_only: admins_only?
    }
  end

  defp check_send(team, files) do
    cond do
      not RecordFile.on?(team) -> {:error, :off}
      files == [] -> {:error, :none}
      length(files) > Service.RecordFile.max_files() -> {:error, :too_many}
      true -> :ok
    end
  end

  # One file: its variants first, then its row.
  defp add(row, %{path: path, name: name}) do
    with {:ok, bytes} <- File.read(path),
         {:ok, prepared} <- Service.RecordFile.prepare(bytes, name) do
      file = %{
        row
        | name: prepared.name,
          kind: prepared.kind,
          content_type: prepared.content_type,
          size: prepared.size,
          pages: prepared.pages,
          width: prepared.width,
          height: prepared.height,
          preview: Map.has_key?(prepared.files, :tile) and prepared.kind == :document,
          file_token: FileStore.new_token()
      }

      keep(file, prepared.files)
    else
      _unreadable -> :unread
    end
  end

  defp keep(file, bytes) do
    with :ok <- put_files(file, bytes),
         {:ok, _file} <- Repo.insert(file) do
      :added
    else
      error ->
        Logger.error("A file did not save: #{inspect(error)}")
        file |> RecordFile.keys() |> Enum.map(&elem(&1, 1)) |> FileStore.delete_later()
        :unsaved
    end
  end

  defp put_files(file, bytes) do
    file
    |> RecordFile.keys()
    |> Enum.reduce_while(:ok, fn {variant, key}, :ok ->
      case FileStore.put(key, Map.fetch!(bytes, variant), RecordFile.content_type(file, variant)) do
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
  What the page says after `call/6`, as `{kind, text}`: "4 files added.", and what was
  left out when some were not.
  """
  def result_text(%{added: added, unread: 0, unsaved: 0}), do: {:info, added_text(added)}

  def result_text(%{added: added, unread: unread, unsaved: unsaved}) do
    read =
      if unread > 0,
        do: [
          Format.count(unread,
            one: "SAR Duty cannot read %d file.",
            many: "SAR Duty cannot read %d files."
          )
        ],
        else: []

    saved =
      if unsaved > 0,
        do: [
          Format.count(unsaved,
            one: "%d file did not save. Add it again.",
            many: "%d files did not save. Add them again."
          )
        ],
        else: []

    {:error, Enum.join([added_text(added)] ++ read ++ saved, " ")}
  end

  defp added_text(0), do: "No files added."
  defp added_text(added), do: Format.count(added, one: "%d file added.", many: "%d files added.")

  @doc "What the page says when `call/6` adds nothing."
  def error_text(:none), do: "Select a file to add"
  def error_text(:too_many), do: "Add up to #{Service.RecordFile.max_files()} files at a time."
  def error_text(:not_attended), do: "Only members who attended add files to an activity."
  def error_text(_reason), do: "This activity does not take files."
end
