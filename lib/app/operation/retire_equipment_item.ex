defmodule App.Operation.RetireEquipmentItem do
  @moduledoc """
  A team admin retires an equipment item, or returns a retired one to service, on every
  team (#1149). It is D4H's `/retire`: the item goes to the team, with the day it retired
  and an optional reason, and every item inside it, at any depth, moves out to the team
  and keeps its status. Returning it makes it In service, still with the team, and clears
  the day and reason. Status never sets or undoes Retired (SaveEquipmentItem). The sync
  then copies the item back, as after Change item.

  Retiring closes the item's open problems (#407) once it's sent, as retired rather
  than fixed. It sends and closes under the item's lock (SaveCheck.locked/2), so a check
  waiting on it then finds the item no longer covered and saves nothing.
  """

  alias App.Accounts.User
  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentProblem
  alias App.Model.EquipmentRetiredReason
  alias App.Model.Team
  alias App.Operation.ApplyEdit
  alias App.Operation.SaveCheck
  alias App.Repo
  alias App.ViewModel.EquipmentRetireFormViewModel

  @doc "The retire form for `team` on the day `now` falls on there."
  def form(%Team{} = team, now) do
    reason_ids = team |> EquipmentRetiredReason.get_all() |> Enum.map(& &1.d4h_retired_reason_id)
    now |> Service.Period.today(team.timezone) |> EquipmentRetireFormViewModel.new(reason_ids)
  end

  @doc """
  `{:ok, item}` as the sync copied it back, `{:error, changeset}` for the form, or
  `{:error, text}` when the service refused it.
  """
  def call(%Team{} = team, %EquipmentItem{team_id: team_id} = item, params, %User{} = user, now)
      when team_id == team.id do
    with {:ok, values} <- team |> form(now) |> EquipmentRetireFormViewModel.validate(params) do
      reason = EquipmentRetiredReason.get_by_d4h_id(team, values.d4h_retired_reason_id)
      row = plan(item, values, reason, team.timezone)

      SaveCheck.locked(item, fn -> retire(team, item, row, user, now) end)
    end
  end

  defp retire(team, item, row, user, now) do
    with {:ok, retired} <- send_row(team, row, user, now) do
      EquipmentProblem.close_open(item, :all, :retired, user, now)
      {:ok, retired}
    end
  end

  @doc "Returns a retired item to service. `{:ok, item}` or `{:error, text}`."
  def return(%Team{} = team, %EquipmentItem{team_id: team_id} = item, %User{} = user, now)
      when team_id == team.id,
      do: send_row(team, return_plan(item), user, now)

  defp send_row(team, row, user, now) do
    with {:ok, id} <- ApplyEdit.call(team, user, row, now),
         do: {:ok, Repo.get_by(EquipmentItem, team_id: team.id, d4h_equipment_id: id)}
  end

  @doc """
  The retire's row: the day it starts on the team's clock, in UTC, as a member's retire
  keeps it, and the reason's id with its name for History. A blank note isn't sent.
  """
  def plan(%EquipmentItem{} = item, %EquipmentRetireFormViewModel{} = values, reason, timezone) do
    retired_at = Service.Convert.day_start(values.retired_on, timezone)

    new =
      %{
        "retired_at" => DateTime.to_iso8601(retired_at),
        "d4h_retired_reason_id" => reason && reason.d4h_retired_reason_id,
        "reason" => reason && reason.title,
        "note" => values.note
      }
      |> Map.reject(fn {_key, value} -> is_nil(value) end)

    %ChangeSetRow{
      action: :retire_equipment_item,
      d4h_record_id: item.d4h_equipment_id,
      old_value: %{"status" => item.status},
      new_value: new
    }
  end

  def return_plan(%EquipmentItem{} = item) do
    %ChangeSetRow{
      action: :return_equipment_item,
      d4h_record_id: item.d4h_equipment_id,
      old_value: %{"status" => item.status},
      new_value: %{"status" => "operational"}
    }
  end
end
