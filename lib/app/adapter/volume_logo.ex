defmodule App.Adapter.VolumeLogo do
  @moduledoc """
  Team logos saved before they moved to the file store (#109): files on the Fly volume,
  `$TEAM_LOGO_PATH/<subdomain>.png`. A logo the store doesn't have is read from here.
  Nothing writes here now. Delete this module, App.Ops.CopyTeamLogos, and
  TEAM_LOGO_PATH once production has run `bin/prod fix copy-team-logos`.
  """

  alias App.Adapter.FileStore
  alias App.Model.Team

  @doc "Where the team's logo was saved, or nil on a server with no TEAM_LOGO_PATH."
  def path(%Team{subdomain: subdomain}) do
    if dir = System.get_env("TEAM_LOGO_PATH"), do: Path.join(dir, "#{subdomain}.png")
  end

  def exists?(%Team{} = team) do
    path = path(team)
    path != nil and File.regular?(path)
  end

  @doc "`{:ok, bytes}`, `{:error, :not_found}`, or `{:error, reason}`."
  def read(%Team{} = team) do
    with path when is_binary(path) <- path(team),
         {:ok, bytes} <- File.read(path) do
      {:ok, bytes}
    else
      missing when missing in [nil, {:error, :enoent}] -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  def delete(%Team{} = team) do
    if path = path(team), do: File.rm(path)
    :ok
  end

  @doc """
  Copies the team's logo on the volume to the file store, reads it back byte for byte,
  and sets `logo_at` when the team has none. Never overwrites one in the store, so it
  can run again. `{:ok, team, outcome}`, or `{:error, reason}`:

  - `:copied`
  - `:same`, the store had it
  - `:newer`, the store has another, saved since
  - `:none`, nothing on the volume
  """
  def copy(%Team{} = team, now) do
    case read(team) do
      {:ok, bytes} -> copy_bytes(team, bytes, now)
      {:error, :not_found} -> {:ok, team, :none}
      {:error, reason} -> {:error, reason}
    end
  end

  defp copy_bytes(team, bytes, now) do
    key = Team.logo_key(team)

    case FileStore.get(key) do
      {:ok, ^bytes} -> {:ok, put_logo_at(team, now), :same}
      {:ok, _newer} -> {:ok, put_logo_at(team, now), :newer}
      {:error, :not_found} -> put(team, key, bytes, now)
      {:error, reason} -> {:error, reason}
    end
  end

  defp put(team, key, bytes, now) do
    with :ok <- FileStore.put(key, bytes),
         {:ok, ^bytes} <- FileStore.get(key) do
      {:ok, put_logo_at(team, now), :copied}
    else
      {:ok, _other} -> {:error, "read back different bytes"}
      {:error, reason} -> {:error, reason}
    end
  end

  defp put_logo_at(%Team{logo_at: nil} = team, now), do: Team.put_logo_at!(team, now)
  defp put_logo_at(team, _now), do: team
end
