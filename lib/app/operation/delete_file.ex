defmodule App.Operation.DeleteFile do
  @moduledoc """
  Deletes one file for good (#1184): its row, and its stored variants queued to go in
  the same transaction (FileStore.delete_later/1). A team admin deletes any file, which
  is how one comes down when someone in it asks, and anyone else only a file they added,
  while they can see it. A file still being checked for viruses can't be deleted until
  it's clean. `may?/2` is that rule.
  """

  alias App.Adapter.FileStore
  alias App.Model.RecordFile
  alias App.Model.Team
  alias App.Repo
  alias Service.Format

  @doc """
  Pure. Whether `who` may delete the file, once it's clean: a team admin, or whoever
  added it while it's one every member sees. `who` is `%{team_admin?:, member:, user:}`.
  """
  def may?(%RecordFile{checking: true}, _who), do: false
  def may?(%RecordFile{}, %{team_admin?: true}), do: true
  def may?(%RecordFile{admins_only: true}, _who), do: false
  def may?(%RecordFile{} = file, who), do: RecordFile.own?(file, who)

  @doc """
  Deletes the file, looked up again through `team`, so another team's is never touched.
  `:ok`, also for one already gone, or `{:error, :not_yours}` for someone `may?/2`
  refuses.
  """
  def call(%Team{id: team_id}, %RecordFile{id: id}, who) do
    case Repo.get_by(RecordFile, id: id, team_id: team_id) do
      nil -> :ok
      file -> if may?(file, who), do: delete(file), else: {:error, :not_yours}
    end
  end

  @doc """
  Deletes each of `files` with call/3, for a Files tab's checked rows: `%{deleted:,
  refused:}`, the files deleted, one already gone among them, and those `may?/2` refused.
  """
  def call_each(%Team{} = team, files, who) do
    {deleted, refused} = Enum.split_with(files, &(call(team, &1, who) == :ok))
    %{deleted: deleted, refused: refused}
  end

  @doc ~s{What call_each/3 did, for a toast: "Deleted 3 files." and any it left, by name.}
  def result_text(%{deleted: deleted, refused: refused}) do
    done =
      if deleted == [],
        do: nil,
        else:
          deleted |> length() |> Format.count(one: "Deleted %d file.", many: "Deleted %d files.")

    left =
      if refused == [],
        do: nil,
        else: "You cannot delete #{refused |> Enum.map(& &1.name) |> Format.and_list()}."

    [done, left] |> Enum.reject(&is_nil/1) |> Enum.join(" ")
  end

  defp delete(file) do
    {:ok, :ok} =
      Repo.transaction(fn ->
        Repo.delete!(file)
        file |> RecordFile.keys() |> Enum.map(&elem(&1, 1)) |> FileStore.delete_later()
      end)

    RecordFile.changed(file)
    :ok
  end
end
