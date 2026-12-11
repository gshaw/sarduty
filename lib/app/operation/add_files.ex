defmodule App.Operation.AddFiles do
  @moduledoc """
  Someone adds files to an activity (#1184): a member who attended it, or a team admin.
  Only a team admin adds to an equipment item, for the item alone or for every item of
  its model (Part 3). The team sees each one as soon as it's added, unless a team admin
  added it Team admins only.

  Each file is read on arrival (Service.RecordFile.prepare/2): a photo loses its
  location and camera data and becomes three JPEGs, and a PDF is kept as it came with a
  picture of its first page. The files go in the file store first, then the row, so a
  row always has its files. Nothing reaches D4H.

  `check/2` is the one rule for who may add, and `may_add?/4` asks it for a person on a
  page. Pages ask it, and `call/6` asks again.

  `call/6` takes the record as an Activity, or `{item, for}` for an EquipmentItem, where
  `for` is `:item` or `:model`, the item's model.
  """

  alias App.Accounts.User
  alias App.Adapter.FileStore
  alias App.Model.Activity
  alias App.Model.Attendance
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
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
  On an equipment item only a team admin adds: `:not_team_admin` for anyone else.
  """
  def check(%EquipmentItem{}, %{team_admin?: true}), do: :ok
  def check(%EquipmentItem{}, _who), do: {:error, :not_team_admin}

  def check(activity, %{team_admin?: team_admin?, attended?: attended?}) do
    cond do
      not Activity.takes_files?(activity) -> {:error, :kind}
      activity.deleted_at != nil -> {:error, :deleted}
      team_admin? or attended? -> :ok
      true -> {:error, :not_attended}
    end
  end

  @doc """
  Whether the person on a page may add files to the record now, for its Add files
  action and its page. `who` is `%{team_admin?:, member:}`, the member they are or nil.
  An activity needs Activity.put_logged_minutes/1.
  """
  def may_add?(%Team{} = team, record, who, now),
    do: RecordFile.on?(team) and check(record, attendance(record, who, now)) == :ok

  defp attendance(%EquipmentItem{}, who, _now), do: who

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
  record: an Activity, or `{item, :item | :model}`. `who` is `%{user:, member:, team_admin?:}`. `admins_only?` sets Team admins
  only on every file, from a team admin only: a member's files are for every member.

  `{:ok, %{added:, unread:, unsaved:}}`: the count of files added, and the names of
  those SAR Duty could not read and those the file store did not take. `{:error, reason}` with nothing
  added: `check/2`'s reasons, `:off`, `:none` for no file, `:too_many`, or `:no_model`
  for an item's model when the item has none.
  """
  def call(
        %Team{} = team,
        {%EquipmentItem{} = item, for},
        %{user: %User{}} = who,
        files,
        admins_only?,
        _now
      )
      when is_list(files) and is_boolean(admins_only?) and for in [:item, :model] do
    team = Repo.get!(Team, team.id)
    item = EquipmentItem.find!(team, item.id)

    with :ok <- check_send(team, files),
         :ok <- check(item, who),
         {:ok, record} <- item_record(item, for) do
      row = row(record, who, admins_only? and who.team_admin?)
      {:ok, files |> Enum.map(&add(row, &1)) |> count()}
    end
  end

  def call(
        %Team{} = team,
        %Activity{} = activity,
        %{user: %User{}} = who,
        files,
        admins_only?,
        now
      )
      when is_list(files) and is_boolean(admins_only?) do
    # The page holds both as they were when it opened; either may have changed since.
    team = Repo.get!(Team, team.id)

    activity =
      Activity |> Repo.get_by!(id: activity.id, team_id: team.id) |> Activity.put_logged_minutes()

    with :ok <- check_send(team, files),
         :ok <- check(activity, attendance(activity, who, now)) do
      row = row(activity, who, admins_only? and who.team_admin?)
      counts = files |> Enum.map(&add(row, &1)) |> count()
      if counts.added > 0, do: Activity.changed(activity)
      {:ok, counts}
    end
  end

  defp item_record(item, :item), do: {:ok, item}

  defp item_record(item, :model) do
    case EquipmentModel.for_item(item) do
      nil -> {:error, :no_model}
      model -> {:ok, model}
    end
  end

  defp row(record, %{user: user, member: member}, admins_only?) do
    record
    |> on_record()
    |> Map.merge(%{
      team_id: record.team_id,
      member_id: member && member.id,
      added_by_user_id: user.id,
      admins_only: admins_only?
    })
  end

  defp on_record(%Activity{id: id}), do: %RecordFile{activity_id: id}
  defp on_record(%EquipmentItem{id: id}), do: %RecordFile{equipment_item_id: id}
  defp on_record(%EquipmentModel{id: id}), do: %RecordFile{equipment_model_id: id}

  defp check_send(team, files) do
    cond do
      not RecordFile.on?(team) -> {:error, :off}
      files == [] -> {:error, :none}
      length(files) > Service.RecordFile.max_files() -> {:error, :too_many}
      true -> :ok
    end
  end

  defp add(row, %{path: path, name: name}) do
    with {:ok, bytes} <- File.read(path),
         {:ok, prepared} <- Service.RecordFile.prepare(bytes, name) do
      file = RecordFile.prepared(row, prepared)

      keep(file, prepared.files, name)
    else
      _unreadable -> {:unread, name}
    end
  end

  defp keep(file, bytes, name) do
    with :ok <- put_files(file, bytes),
         {:ok, _file} <- Repo.insert(file) do
      :added
    else
      error ->
        Logger.error("A file did not save: #{inspect(error)}")
        file |> RecordFile.keys() |> Enum.map(&elem(&1, 1)) |> FileStore.delete_later()
        {:unsaved, name}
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
    %{
      added: Enum.count(results, &(&1 == :added)),
      unread: for({:unread, name} <- results, do: name),
      unsaved: for({:unsaved, name} <- results, do: name)
    }
  end

  @doc """
  What the page says after `call/6`, as `{kind, text}`: "4 files added.", and what was
  left out when some were not.
  """
  def result_text(%{added: added, unread: [], unsaved: []}), do: {:info, added_text(added)}

  def result_text(%{added: added, unread: unread, unsaved: unsaved}) do
    read = if unread != [], do: ["SAR Duty cannot read #{Format.and_list(unread)}."], else: []

    saved =
      case unsaved do
        [] -> []
        [name] -> ["#{name} did not save. Add it again."]
        names -> ["#{Format.and_list(names)} did not save. Add them again."]
      end

    {:error, Enum.join([added_text(added)] ++ read ++ saved, " ")}
  end

  defp added_text(0), do: "No files added."
  defp added_text(added), do: Format.count(added, one: "%d file added.", many: "%d files added.")

  def error_text(:none), do: "Select a file to add"
  def error_text(:too_many), do: "Add up to #{Service.RecordFile.max_files()} files at a time."
  def error_text(:not_attended), do: "Only members who attended add files to an activity."
  def error_text(:not_team_admin), do: "Only team admins add files to an item."
  def error_text(:no_model), do: "This item has no model. Add the files to the item."
  def error_text(_reason), do: "This activity does not take files."
end
