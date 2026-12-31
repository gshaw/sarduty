defmodule App.Worker.DeletePhotoCopiesWorker do
  @moduledoc """
  Deletes the photo copies (#110) of every team with ID cards and Member photos off, once
  a night, since nothing keeps them current there. Its own job rather than part of the
  refresh: a team whose key D4H rejected gets no refresh that works, and a demo team gets
  none. It makes no D4H call.
  """

  use Oban.Worker, queue: :files, max_attempts: 3

  alias App.Adapter.FileStore
  alias App.Model.Team
  alias App.Repo

  require Logger

  @impl Oban.Worker
  def perform(_job) do
    Team
    |> Repo.all()
    |> Enum.reject(&Team.keeps_photo_copies?/1)
    |> Enum.each(&delete_copies/1)
  end

  defp delete_copies(team) do
    case FileStore.keys(:teams, team.id, :photo_copy) do
      {:ok, keys} ->
        FileStore.delete_later(keys)

      {:error, reason} ->
        Logger.warning("team #{team.id}'s photo copies not listed: #{inspect(reason)}")
    end
  end
end
