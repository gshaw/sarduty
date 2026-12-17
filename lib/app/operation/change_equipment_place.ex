defmodule App.Operation.ChangeEquipmentPlace do
  @moduledoc """
  A team admin renames or deletes one of the team's item places, D4H's equipment
  locations (#1149), on D4H or SAR Duty Records. Neither merges places, so a name
  another place has, ignoring case, is refused and nothing is sent. A place is deleted
  only with no item of any status in it.
  """

  alias App.Accounts.User
  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentPlace
  alias App.Model.Team
  alias App.Operation.ApplyEquipmentListRows
  alias App.ViewData.EquipmentSettings
  alias App.ViewModel.EquipmentNameFormViewModel

  @doc "`{:ok, place}`, `{:error, changeset}` for the form, or `{:error, text}`."
  def rename(%Team{} = team, %EquipmentPlace{} = place, params, %User{} = user, now) do
    true = place.team_id == team.id

    with {:ok, %{title: title}, changeset} <- EquipmentNameFormViewModel.check(params, :place) do
      place
      |> plan_rename(title, EquipmentSettings.lists(team))
      |> apply_rename(place, changeset, {team, user, now})
    end
  end

  defp apply_rename(:unchanged, place, _changeset, _context), do: {:ok, place}

  defp apply_rename({:error, text}, _place, changeset, _context),
    do: {:error, EquipmentNameFormViewModel.name_error(changeset, text)}

  defp apply_rename({:ok, row}, place, _changeset, {team, user, now}) do
    with {:ok, _rows} <- ApplyEquipmentListRows.call(team, user, [row], now),
         do: {:ok, EquipmentPlace.get_by_d4h_id(team, place.d4h_location_id)}
  end

  @doc "What renaming `place` to `title` does: `:unchanged`, `{:ok, row}`, or `{:error, text}`."
  def plan_rename(%EquipmentPlace{} = place, title, %{places: places}) do
    taken =
      Enum.find(places, fn other ->
        other.d4h_location_id != place.d4h_location_id and
          EquipmentItem.same_name?(other.title, title)
      end)

    cond do
      taken ->
        {:error, "Another place is called #{taken.title}."}

      place.title == title ->
        :unchanged

      true ->
        {:ok,
         %ChangeSetRow{
           action: :rename_equipment_place,
           d4h_record_id: place.d4h_location_id,
           old_value: %{"title" => place.title},
           new_value: %{"title" => title}
         }}
    end
  end

  @doc "Whether an item of any status is in `place`, which keeps it from being deleted."
  def used?(%EquipmentPlace{} = place, %{items: items}),
    do: Enum.any?(items, &(&1.d4h_location_id == place.d4h_location_id))

  @doc "The row that deletes `place`, `{:ok, row}`, or `{:error, text}` when items are in it."
  def plan_delete(%EquipmentPlace{} = place, lists) do
    if used?(place, lists) do
      count = length(EquipmentSettings.place_items(place, lists.items))
      fix = "Give each item another place first."
      {:error, EquipmentSettings.in_use_text(place.title, count, fix)}
    else
      {:ok,
       %ChangeSetRow{
         action: :delete_equipment_place,
         d4h_record_id: place.d4h_location_id,
         old_value: %{"title" => place.title},
         new_value: %{}
       }}
    end
  end

  def delete(%Team{} = team, %EquipmentPlace{} = place, %User{} = user, now) do
    true = place.team_id == team.id

    with {:ok, row} <- plan_delete(place, EquipmentSettings.lists(team)),
         {:ok, _rows} <- ApplyEquipmentListRows.call(team, user, [row], now),
         do: :ok
  end
end
