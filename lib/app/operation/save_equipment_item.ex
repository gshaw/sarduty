defmodule App.Operation.SaveEquipmentItem do
  @moduledoc """
  A team admin adds, changes, or deletes an equipment item (#271, docs/records.md). A
  Records team changes every field; a D4H team adds an item with a category, and changes
  only its status, barcode, and notes (#1149). No save retires an item or returns it to
  service: RetireEquipmentItem does. plan/5 turns the form into a change set
  row, applied through App.Operation.ApplyEdit; the sync then copies the item back.
  """

  alias App.Accounts.User
  alias App.Adapter.D4H
  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentKind
  alias App.Model.Team
  alias App.Operation.ApplyEdit
  alias App.Repo
  alias App.ViewModel.EquipmentItemFormViewModel

  @doc """
  `{:ok, item}`, `{:error, changeset}` for the form, or `{:error, text}` when the service
  refused the change or couldn't be read. `item` is the item as the form showed it, so
  only what the person changed is sent.
  """
  def call(%Team{} = team, item, params, %User{} = user, now) do
    item = item && Repo.preload(item, :member)
    form = EquipmentItemFormViewModel.from_item(item, team.timezone)

    service = D4H.service(team)

    with {:ok, values} <- EquipmentItemFormViewModel.validate(form, params, service),
         {:ok, kind} <- kind(team, form, params, values),
         {:ok, row} <-
           item |> plan(values, team.timezone, service, kind) |> unless_retired(team) do
      save(row, team, item, user, now)
    end
  end

  # A status leaves a retired item's date and reason behind (#1149), so a status goes
  # only once the service says the item isn't retired, though the copy may not know yet.
  defp unless_retired(
         %ChangeSetRow{action: :update_equipment_item, new_value: %{"status" => _}} = row,
         team
       ) do
    case team |> D4H.build_context_from_team() |> D4H.fetch_equipment_item(row.d4h_record_id) do
      {:ok, %{status: "retired"}} -> {:ok, without_status(row)}
      {:ok, _item} -> {:ok, row}
      {:error, error} -> {:error, D4H.error_text(team, error)}
    end
  end

  defp unless_retired(row, _team), do: {:ok, row}

  @doc "The row with no status, or `:unchanged` when that was its only change."
  def without_status(%ChangeSetRow{} = row) do
    case Map.delete(row.new_value, "status") do
      new when new == %{} -> :unchanged
      new -> %{row | new_value: new, old_value: Map.delete(row.old_value, "status")}
    end
  end

  # Only a D4H add sends the category. One another team has, or one gone since the form
  # opened, is no category.
  defp kind(team, %{adding: true} = form, params, %{d4h_kind_id: id})
       when is_integer(id) do
    case EquipmentKind.get_by_d4h_id(team, id) do
      nil ->
        {:error,
         form
         |> EquipmentItemFormViewModel.changeset(params, D4H.service(team))
         |> Ecto.Changeset.add_error(:d4h_kind_id, "Choose a category.")
         |> Map.put(:action, :insert)}

      kind ->
        {:ok, kind}
    end
  end

  defp kind(_team, _form, _params, _values), do: {:ok, nil}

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
  are in `service` (`:d4h` or `:records`). `kind` is the category chosen, a D4H add's.
  An update names only the fields that differ, with their old values beside them. On
  D4H only the status, barcode, and notes change. A retired item's status never changes
  here, on either kind of team: Return to service does that (RetireEquipmentItem). A brand or model that differs only in
  case is no change, and a change to either sends both, so Records finds the model under
  its brand.

  A D4H add has no type or status, since D4H takes the type from the category and adds
  every item In service, and leaves out every blank field, since D4H's add takes no null.
  The team is no place there: D4H adds an item to the team when it names none. The row
  keeps the category's name as `kind` beside its ids, for History.
  """
  def plan(item, values, timezone, service, kind \\ nil)

  @d4h_changes ["status", "barcode", "notes"]

  def plan(nil, %EquipmentItemFormViewModel{} = values, timezone, :records, _kind) do
    %ChangeSetRow{
      action: :create_equipment_item,
      old_value: %{},
      new_value: fields(values, timezone)
    }
  end

  def plan(nil, %EquipmentItemFormViewModel{} = values, timezone, :d4h, %EquipmentKind{} = kind) do
    new =
      values
      |> fields(timezone)
      |> Map.drop(["item_type", "status"])
      |> Map.reject(fn {key, value} ->
        is_nil(value) or {key, value} == {"place", %{"type" => "Team"}}
      end)
      |> Map.merge(%{
        "kind" => kind.title,
        "d4h_kind_id" => kind.d4h_kind_id,
        "d4h_category_id" => kind.d4h_category_id
      })

    %ChangeSetRow{action: :create_equipment_item, old_value: %{}, new_value: new}
  end

  def plan(
        %EquipmentItem{} = item,
        %EquipmentItemFormViewModel{} = values,
        timezone,
        service,
        _kind
      ) do
    old = item |> EquipmentItemFormViewModel.from_item(timezone) |> fields(timezone)

    all = fields(values, timezone)

    new =
      all
      |> then(&if service == :d4h, do: Map.take(&1, @d4h_changes), else: &1)
      |> keep_status(item)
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

  defp keep_status(new, item) do
    if EquipmentItemFormViewModel.status_changes?(item),
      do: new,
      else: Map.delete(new, "status")
  end

  defp same?(key, old, new) when key in ["brand", "model"],
    do: EquipmentItem.same_name?(old, new)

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
      "notes" => values.notes,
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
