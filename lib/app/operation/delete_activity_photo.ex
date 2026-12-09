defmodule App.Operation.DeleteActivityPhoto do
  @moduledoc """
  Deletes one activity photo, waiting or accepted (#1032): the row and its three files,
  for good. A team admin deletes any, which is how a photo is taken down when someone
  in it asks, and whoever added a photo deletes their own. `may?/2` is that rule. The
  files go first, so a row that is gone never leaves a file behind; a photo whose files
  did not delete stays, to delete again.
  """

  alias App.Adapter.FileStore
  alias App.Model.ActivityPhoto
  alias App.Model.Team
  alias App.Repo

  require Logger

  @doc """
  Pure. Whether `who` may delete the photo: a team admin, or whoever added it
  (ActivityPhoto.own?/2). `who` is `%{team_admin?:, member:, user:}`.
  """
  def may?(%ActivityPhoto{}, %{team_admin?: true}), do: true
  def may?(%ActivityPhoto{} = photo, who), do: ActivityPhoto.own?(photo, who)

  @doc """
  Deletes the photo, looked up again through `team`, so another team's is never
  touched. `:ok`, also for one that is gone already, `{:error, :not_yours}` for someone
  `may?/2` refuses, or `{:error, :files}` when the file store refused: the photo stays.
  """
  def call(%Team{id: team_id}, %ActivityPhoto{id: id}, who) do
    case Repo.get_by(ActivityPhoto, id: id, team_id: team_id) do
      nil -> :ok
      photo -> if may?(photo, who), do: delete(photo), else: {:error, :not_yours}
    end
  end

  defp delete(photo) do
    case delete_files(photo) do
      :ok ->
        Repo.delete!(photo)
        ActivityPhoto.changed(photo.activity_id)
        :ok

      error ->
        Logger.error("An activity photo's files did not delete: #{inspect(error)}")
        {:error, :files}
    end
  end

  defp delete_files(photo) do
    photo
    |> ActivityPhoto.keys()
    |> Enum.reduce_while(:ok, fn {_size, key}, :ok ->
      case FileStore.delete(key) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end
end
