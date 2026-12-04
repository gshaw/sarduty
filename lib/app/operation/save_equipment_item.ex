defmodule App.Operation.SaveEquipmentItem do
  @moduledoc """
  A team admin adds, changes, or deletes an equipment item of a team on SAR Duty Records
  (#271, docs/records.md), or changes an item's status and barcode on a D4H team. plan/4
  turns the form into a change set row, applied through App.Operation.ApplyEdit; the
  sync then copies the item back.
  """

  alias App.Accounts.User
  alias App.Adapter.D4H
  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentItem
  alias App.Model.Team
  alias App.Operation.ApplyEdit
  alias App.Repo
  alias App.ViewModel.EquipmentItemFormViewModel

  @doc """
  `{:ok, item}`, `{:error, changeset}` for the form, or `{:error, text}` when Records
  refused the change.
  """
  def call(%Team{} = team, item, params, %User{} = user, now) do
    item = item && Repo.preload(item, :member)
    form = EquipmentItemFormViewModel.from_item(item, team.timezone)

    service = D4H.service(team)

    with {:ok, values} <- EquipmentItemFormViewModel.validate(form, params, service) do
      item |> plan(values, team.timezone, service) |> save(team, item, user, now)
    end
  end

  defp save(:unchanged, _team, item, _user, _now), do: {:ok, item}

  defp save(row, team, _item, user, now) do
    with {:ok, id} <- ApplyEdit.call(team, user, row, now),
         do: {:ok, Repo.get_by(EquipmentItem, team_id: team.id, d4h_equipment_id: id)}
  end

  @doc "Deletes an item. `:ok` or `{:error, text}`, such as when items are inside it."
  def delete(%Team{} = team, %EquipmentItem{team_id: team_id} = item, %User{} = user, now)
      when team_id == team.id do
    row = %ChangeSetRow{
      action: :delete_equipment_item,
      d4h_record_id: item.d4h_equipment_id,
      old_value: %{"title" => item.title},
      new_value: %{}
    }

    with {:ok, _id} <- ApplyEdit.call(team, user, row, now), do: :ok
  end

  @doc """
  The change set row for the form's values, or `:unchanged`, on a team whose records
  are in `service` (`:d4h` or `:records`). An update names only the fields that differ,
  with their old values beside them. Only Records adds items, and on D4H only the
  status and barcode change. A brand or model that differs only in case is no change,
  and a change to either sends both, so Records finds the model under its brand.
  """
  def plan(nil, %EquipmentItemFormViewModel{} = values, timezone, :records) do
    %ChangeSetRow{
      action: :create_equipment_item,
      old_value: %{},
      new_value: fields(values, timezone)
    }
  end

  def plan(%EquipmentItem{} = item, %EquipmentItemFormViewModel{} = values, timezone, service) do
    old = item |> EquipmentItemFormViewModel.from_item(timezone) |> fields(timezone)

    all = fields(values, timezone)

    new =
      all
      |> then(&if service == :d4h, do: Map.take(&1, ["status", "barcode"]), else: &1)
      |> Map.reject(fn {key, value} -> same?(key, old[key], value) end)
      |> pair_brand_and_model(all)

    if new == %{} do
      :unchanged
    else
      %ChangeSetRow{
        action: :update_equipment_item,
        d4h_record_id: item.d4h_equipment_id,
        old_value: Map.take(old, Map.keys(new)),
        new_value: new
      }
    end
  end

  defp same?(key, old, new) when key in ["brand", "model"] and is_binary(old) and is_binary(new),
    do: String.downcase(old) == String.downcase(new)

  defp same?(_key, old, new), do: old == new

  @brand_and_model ["brand", "model"]

  defp pair_brand_and_model(new, all) do
    if Enum.any?(@brand_and_model, &Map.has_key?(new, &1)),
      do: Map.merge(new, Map.take(all, @brand_and_model)),
      else: new
  end

  defp fields(values, timezone) do
    %{
      "title" => values.title,
      "item_type" => values.item_type,
      "brand" => values.brand,
      "model" => values.model,
      "status" => values.status,
      "place" => place(values),
      "barcode" => values.barcode,
      "serial" => values.serial,
      "expires_at" =>
        values.expires_on &&
          values.expires_on
          |> Service.Convert.local_to_utc(~T[00:00:00], timezone)
          |> DateTime.to_iso8601()
    }
  end

  defp place(%{place: "new", new_place: title}), do: %{"title" => title}
  defp place(%{place: "Team"}), do: %{"type" => "Team"}

  defp place(%{place: value}) do
    [type, id] = String.split(value, ":")
    %{"type" => type, "id" => String.to_integer(id)}
  end
end
