defmodule App.Staging do
  @moduledoc """
  Staging (docs/deployment.md#staging): the release production runs, on a copy of its
  data, on any host that starts with `staging.`. A copy holds every team's real members, and its jobs
  would message them as production does, so it sends only to the addresses and numbers in
  STAGING_SEND_TO. The rest stays in the Outbox, at /admin/outbox.
  """

  import Ecto.Query

  alias App.Adapter.D4H
  alias App.Model.Team
  alias App.Repo

  @live_records "records.sarduty.com"

  @doc "Whether this is staging."
  def on?, do: config()[:on] == true

  @doc "Whether email or a text may go to every one of `recipients`. Always, off staging."
  def sends_to?(recipients), do: not on?() or allowed?(recipients, config()[:send_to] || [])

  @doc "Pure. Whether each recipient is on the list. Nobody is not a yes."
  def allowed?([], _list), do: false
  def allowed?(recipients, list), do: Enum.all?(recipients, &(plain(&1) in list))

  @doc "Pure. STAGING_SEND_TO, emails and E.164 numbers split by commas, as a list."
  def parse_list(text),
    do: text |> String.split(",") |> Enum.map(&plain/1) |> Enum.reject(&(&1 == ""))

  @doc "Pure. Whether a database URL is staging's: its database's name says so."
  def database?(url), do: url |> URI.parse() |> Map.get(:path) |> to_string() =~ "staging"

  @doc """
  Moves a copy's Records teams to staging's Records, before any job runs. Their keys work
  on production's, so a team left on it would change the real one.
  """
  def move_records_teams(repo \\ Repo) do
    if on?() do
      host = D4H.records_host()
      if host == @live_records, do: raise("Staging needs RECORDS_HOST, its own Records.")

      Team
      |> where([t], t.d4h_api_host == @live_records)
      |> repo.update_all(set: [d4h_api_host: host])
    end

    :ok
  end

  defp plain(recipient), do: recipient |> String.trim() |> String.downcase()

  defp config, do: Application.get_env(:sarduty, __MODULE__, [])
end
