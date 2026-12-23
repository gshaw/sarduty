defmodule App.Operation.RefreshD4HData.UpsertOffCallTimes do
  @moduledoc """
  Reads the team's off call times from D4H (#1267), for the full refresh, the 10 minute
  sync, and turning On call on. It saves none of them: App.Operation.MatchOffCall compares
  them with each member's own, so no read writes over a change D4H doesn't have yet.

  D4H's answer that the module is off turns `d4h_on_call` off. Any other 403 is a key that
  can't read them, and changes nothing. Neither reaches the sync's rejected-key rescue,
  which would stop every sync for the team.
  """

  alias App.Adapter.D4H
  alias App.Model.Team
  alias App.Operation.MatchOffCall

  require Logger

  @doc """
  Asks D4H whether a team it gets no copy for has on call on (#1267), and keeps the answer
  in `d4h_on_call`. With the team's switch on, a yes matches every member, which sends
  everything still to come. Without a yes or no the last answer stays, and nothing fails:
  no page is waiting for it.
  """
  def ask(d4h, %Team{} = team, now \\ DateTime.utc_now()) do
    case D4H.fetch_duties_head(d4h) do
      {:ok, _head} when team.on_call_enabled -> call(d4h, team, now)
      {:ok, _head} -> MatchOffCall.set_d4h_on_call(team, true)
      :off -> MatchOffCall.set_d4h_on_call(team, false)
      {:refused, _error} -> :ok
    end

    :ok
  rescue
    error in [D4H.Error, Req.TransportError] ->
      Logger.warning("No on call answer for team #{team.id}: #{Exception.message(error)}")
      :ok
  end

  @doc """
  `{:ok, team}` once every member matches, `:off`, or `{:refused, error}`, as
  D4H.fetch_duties/2 answers. Never call it inside a transaction (App.Lock).
  """
  def call(d4h, %Team{} = team, now \\ DateTime.utc_now()) do
    case D4H.fetch_duties(d4h, now) do
      {:ok, duties} ->
        team = MatchOffCall.set_d4h_on_call(team, true)
        MatchOffCall.all(team, duties, now)
        {:ok, team}

      :off ->
        MatchOffCall.set_d4h_on_call(team, false)
        :off

      {:refused, error} ->
        Logger.warning("D4H refused team #{team.id}'s key its off call times")
        {:refused, error}
    end
  end
end
