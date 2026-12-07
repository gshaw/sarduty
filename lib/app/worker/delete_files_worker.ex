defmodule App.Worker.DeleteFilesWorker do
  @moduledoc """
  Deletes files from the file store by key, queued by `FileStore.delete_later/1` (#1161),
  so a store that refuses a delete gets it again later and a save never waits on it. Any
  key left fails the job, and Oban tries them all again; a key already gone is `:ok`.
  """

  use Oban.Worker, queue: :default, max_attempts: 10

  alias App.Adapter.FileStore

  require Logger

  @doc "Queues the keys' delete, in the caller's transaction when there is one. `:ok`."
  def enqueue(keys) when is_list(keys) do
    %{keys: keys} |> new() |> Oban.insert!()
    :ok
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"keys" => keys}}) do
    case Enum.reject(keys, &deleted?/1) do
      [] -> :ok
      left -> {:error, "#{length(left)} of #{length(keys)} files not deleted"}
    end
  end

  # A server with no store never kept the file.
  defp deleted?(key) do
    case FileStore.delete(key) do
      :ok ->
        true

      {:error, :off} ->
        true

      {:error, reason} ->
        Logger.warning("File not deleted, will retry: #{inspect(reason)}")
        false
    end
  end
end
