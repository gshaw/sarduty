defmodule App.Worker.DeleteFilesWorker do
  @moduledoc """
  Deletes files by key for `FileStore.delete_later/1` (#1161). The job carries the keys
  because the rows that named them are gone by the time it runs.
  """

  use Oban.Worker, queue: :default, max_attempts: 10

  alias App.Adapter.FileStore

  require Logger

  @doc false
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

  defp deleted?(key) do
    case FileStore.delete(key) do
      :ok ->
        true

      {:error, reason} ->
        Logger.warning("File not deleted, will retry: #{inspect(reason)}")
        false
    end
  end
end
