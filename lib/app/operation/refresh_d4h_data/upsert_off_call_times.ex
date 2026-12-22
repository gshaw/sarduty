defmodule App.Operation.RefreshD4HData.UpsertOffCallTimes do
  @moduledoc """
  Copies the team's off call times (#1267), and the on call times of members D4H starts
  off call: every one that covers now or is still to come, in one transaction, keyed by
  D4H id. Ones D4H no longer has go. Ones that have ended stay, since D4H isn't asked for
  them. Runs while the team shows its On call page: in the full refresh every night, in
  the sync when the list's head moved, and when a team admin turns the page on.

  D4H's answer that the module is off turns `d4h_on_call` off, which hides the page. Any
  other 403 is a key that can't read them, and changes nothing. Neither reaches the
  sync's rejected-key rescue, which would stop every sync for the team.
  """

  import Ecto.Query

  alias App.Adapter.D4H
  alias App.Lock
  alias App.Model.Member
  alias App.Model.OffCallTime
  alias App.Model.Team
  alias App.Repo

  require Logger

  @doc """
  Asks D4H whether a team that doesn't show its On call page has on call on (#1267), and
  keeps the answer in `d4h_on_call`. With the team's switch on, a yes shows the page, so
  the times are read first. Without a yes or no the last answer stays, and nothing fails:
  no page is waiting for it.
  """
  def ask(d4h, %Team{} = team) do
    case D4H.fetch_duties_head(d4h) do
      {:ok, _head} when team.on_call_enabled -> call(d4h, team)
      {:ok, _head} -> set_d4h_on_call(team, true)
      :off -> set_d4h_on_call(team, false)
      {:refused, _error} -> :ok
    end

    :ok
  rescue
    error in [D4H.Error, Req.TransportError] ->
      Logger.warning("No on call answer for team #{team.id}: #{Exception.message(error)}")
      :ok
  end

  @doc """
  `{:ok, team}` once the times are copied, `:off`, or `{:refused, error}`, as
  D4H.fetch_duties/2 answers. One read a team at a time, D4H's answer and the copy
  together: a sync, the full refresh, and a team admin turning the page on can overlap,
  and the slower one would put back an older list. Never call it inside a transaction
  (App.Lock).
  """
  def call(d4h, %Team{} = team, now \\ DateTime.utc_now()),
    do: Lock.run("off_call_times:#{team.id}", fn -> copy(d4h, team, now) end)

  defp copy(d4h, team, now) do
    case D4H.fetch_duties(d4h, now) do
      {:ok, duties} ->
        {:ok, count} = Repo.transaction(fn -> replace(team, duties, now) end)
        Logger.info("Copied #{count} off call times for team #{team.id}")
        {:ok, set_d4h_on_call(team, true)}

      :off ->
        set_d4h_on_call(team, false)
        :off

      {:refused, error} ->
        Logger.warning("D4H refused team #{team.id}'s key its off call times")
        {:refused, error}
    end
  end

  defp replace(team, duties, now) do
    member_ids =
      Member
      |> where([m], m.team_id == ^team.id)
      |> select([m], {m.d4h_member_id, m.id})
      |> Repo.all()
      |> Map.new()

    stamp = DateTime.utc_now()

    # A member not copied yet: the sync that adds them reads this list again.
    rows =
      for duty <- duties, member_id = member_ids[duty.d4h_member_id] do
        duty
        |> OffCallTime.fields_from()
        |> Map.merge(%{
          team_id: team.id,
          member_id: member_id,
          inserted_at: stamp,
          updated_at: stamp
        })
      end

    # Postgres takes at most 65,535 parameters a statement, and a row has 10.
    for chunk <- Enum.chunk_every(rows, 1000) do
      Repo.insert_all(OffCallTime, chunk,
        on_conflict: {:replace_all_except, [:id, :team_id, :inserted_at]},
        conflict_target: [:team_id, :d4h_duty_id]
      )
    end

    ids = Enum.map(rows, & &1.d4h_duty_id)

    team
    |> OffCallTime.open_query(now)
    |> where([t], t.d4h_duty_id not in ^ids)
    |> Repo.delete_all()

    length(rows)
  end

  defp set_d4h_on_call(%Team{d4h_on_call: answer} = team, answer), do: team

  defp set_d4h_on_call(team, answer) do
    Logger.info("D4H on call #{if answer, do: "on", else: "off"} for team #{team.id}")
    team |> Ecto.Changeset.change(d4h_on_call: answer) |> Repo.update!()
  end
end
