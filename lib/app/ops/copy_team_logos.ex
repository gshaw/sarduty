defmodule App.Ops.CopyTeamLogos do
  @moduledoc """
  Copies each team's logo from the Fly volume to the file store (#109), and lists every
  team with its outcome, the proof that the volume's files can go. Safe to run again. A
  one-off: delete it with App.Adapter.VolumeLogo once it has run.
  """

  use App.Ops.Task,
    name: "copy-team-logos",
    usage: "fix copy-team-logos",
    summary: "Copies team logos from the volume to the file store (#109).",
    write: true

  import Ecto.Query

  alias App.Adapter.FileStore
  alias App.Adapter.VolumeLogo
  alias App.Model.Team
  alias App.Repo

  @impl App.Ops.Task
  def run([]) do
    if FileStore.available?() do
      now = DateTime.utc_now()
      teams = Team |> order_by([t], t.id) |> Repo.all()
      rows = Enum.map(teams, &[&1.id, &1.subdomain, outcome(&1, now)])
      {:ok, %{columns: ["id", "subdomain", "outcome"], rows: rows}}
    else
      {:error, "This server has no file store."}
    end
  end

  def run(_args), do: {:error, "Usage: " <> usage()}

  defp outcome(team, now) do
    case VolumeLogo.copy(team, now) do
      {:ok, _team, :copied} -> "copied"
      {:ok, _team, :same} -> "already in the store"
      {:ok, _team, :newer} -> "kept the store's, saved since"
      {:ok, team, :none} -> not_on_volume(team)
      {:error, reason} -> failed(reason)
    end
  end

  defp not_on_volume(%Team{logo_at: nil}), do: "no logo"

  defp not_on_volume(team) do
    case team |> Team.logo_key() |> FileStore.get() do
      {:ok, _bytes} -> "in the store, none on the volume"
      {:error, :not_found} -> "MISSING: has logo_at, but no file anywhere"
      {:error, reason} -> failed(reason)
    end
  end

  defp failed(reason) when is_binary(reason), do: "FAILED: #{reason}"
  defp failed(reason), do: "FAILED: #{inspect(reason)}"
end
