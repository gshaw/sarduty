defmodule App.Operation.SetMemberRetired do
  @moduledoc """
  A team admin marks a member as retired, or as rejoined, from their Standing tab, on
  every team (#1053). It is D4H's retire and unretire: the member stays, with the day
  they retired as their leave date, and stops counting as a manager. Members are never
  deleted.

  D4H refuses to retire a member who holds any of the team's items, whatever the item's
  status, and its refusal doesn't say why (tested 2026-11-12). So this refuses first, on
  D4H and Records teams alike, and says so.

  A member back after more than 30 days retired gets that time as an away period in the
  same step (#1189). The copy has no leave date after it, so the next sync sees no change
  and adds none.
  """

  alias App.Accounts.User
  alias App.Adapter.D4H
  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentItem
  alias App.Model.Member
  alias App.Model.Team
  alias App.Operation.AddAwayPeriod
  alias App.Operation.ApplyEdit
  alias App.Operation.SaveMember
  alias App.Repo

  @doc "`{:ok, member, away_period}`, with the away period a rejoin added or nil, or `{:error, text}`."
  def call(%Team{} = team, %Member{team_id: team_id} = member, retired?, %User{} = user, now)
      when team_id == team.id do
    left_at =
      now |> Service.Period.today(team.timezone) |> Service.Convert.day_start(team.timezone)

    with :ok <- check(team, member, retired?, now),
         {:ok, _d4h_member_id} <-
           ApplyEdit.call(team, user, plan(member, retired?, left_at), now) do
      save_copy(team, member, retired?, left_at, user, now)
    end
  end

  # What D4H now has, so the tab shows it at once; the next sync confirms it.
  defp save_copy(_team, member, true = _retired?, left_at, _user, _now) do
    saved =
      member |> Ecto.Changeset.change(d4h_status: "RETIRED", left_at: left_at) |> Repo.update!()

    {:ok, saved, nil}
  end

  # The leave date as saved now, not the page's: another tab or the sync may have rejoined
  # them and added the time away already (#1189).
  defp save_copy(team, member, false = _retired?, _left_at, user, now) do
    {:ok, {saved, period}} =
      Repo.transact(fn ->
        current = Member.lock_by(id: member.id, team_id: team.id)

        saved =
          current
          |> Ecto.Changeset.change(d4h_status: "OPERATIONAL", left_at: nil)
          |> Repo.update!()

        {:ok, {saved, time_away(team, saved, current.left_at, user, now)}}
      end)

    {:ok, saved, period}
  end

  defp time_away(team, saved, left_at, user, now) do
    case AddAwayPeriod.rejoined(team, saved, left_at, user, now) do
      {:ok, period} -> period
      _none_or_refused -> nil
    end
  end

  defp check(team, member, true = _retired?, now) do
    held = team |> EquipmentItem.held_by(member) |> length()

    cond do
      SaveMember.last_admin?(team, member, now) ->
        {:error, "Make another member a team admin first."}

      held > 0 ->
        {:error, held_text(member, held, D4H.service_name(team))}

      true ->
        :ok
    end
  end

  defp check(_team, _member, false = _retired?, _now), do: :ok

  # "Sam Rivera still holds 1 item. Get it back and move it in D4H first." The API
  # can't move an item, so the team admin does it in D4H's web app.
  defp held_text(member, held, service) do
    items = Service.Format.count(held, one: "%d item", many: "%d items")
    "#{member.name} still holds #{items}. Get it back and move it in #{service} first."
  end

  def plan(%Member{} = member, true = _retired?, left_at) do
    %ChangeSetRow{
      action: :retire_member,
      member_id: member.id,
      d4h_record_id: member.d4h_member_id,
      old_value: %{"status" => member.d4h_status},
      new_value: %{"status" => "RETIRED", "left_at" => DateTime.to_iso8601(left_at)}
    }
  end

  def plan(%Member{} = member, false = _retired?, _now) do
    %ChangeSetRow{
      action: :rejoin_member,
      member_id: member.id,
      d4h_record_id: member.d4h_member_id,
      old_value: %{"status" => member.d4h_status},
      new_value: %{"status" => "OPERATIONAL"}
    }
  end
end
