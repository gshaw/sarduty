defmodule App.Operation.ChangeEquipmentCategory do
  @moduledoc """
  A team admin adds, renames, or deletes one of the team's categories, D4H's equipment
  kinds (#1149). A Records team adds them here; a D4H team adds them in D4H, which files
  each under a category group of its own that SAR Duty doesn't copy. Both rename and
  delete the team's own: D4H took a team kind's add, rename, and delete on South Fraser
  (AS13, 2026-12-07), and refuses deleting one an item has. Categories never merge, so
  a name another category has, the organization's included, is refused. The
  organization's categories are never changed.
  """

  alias App.Accounts.User
  alias App.Adapter.D4H
  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentKind
  alias App.Model.Team
  alias App.Operation.ApplyEquipmentListRows
  alias App.ViewData.EquipmentSettings
  alias App.ViewModel.EquipmentNameFormViewModel

  @doc """
  Adds a category from the form's `params`, on a Records team. `{:ok, kind}`, nil when
  the service's answer couldn't be read; `{:error, changeset}`; or `{:error, text}`.
  """
  def add(%Team{} = team, params, %User{} = user, now) do
    with {:ok, values, changeset} <- EquipmentNameFormViewModel.check(params, :category) do
      values
      |> plan_add(EquipmentSettings.lists(team), D4H.service(team))
      |> apply_add(changeset, {team, user, now})
    end
  end

  defp apply_add({:ok, row}, _changeset, {team, user, now}) do
    with {:ok, [recorded]} <- ApplyEquipmentListRows.call(team, user, [row], now),
         do: {:ok, added(team, recorded.answer)}
  end

  defp apply_add(refused, changeset, _context), do: refused(refused, changeset)

  defp added(_team, nil), do: nil
  defp added(team, answer), do: EquipmentKind.get_by_d4h_id(team, answer.d4h_kind_id)

  defp refused({:error, :title, text}, changeset),
    do: {:error, EquipmentNameFormViewModel.name_error(changeset, text)}

  defp refused({:error, text}, _changeset), do: {:error, text}

  @doc """
  The row that adds a category with the form's `values`: `{:ok, row}`, `{:error, :title,
  text}` for a taken name, or `{:error, text}` on a D4H team.
  """
  def plan_add(%EquipmentNameFormViewModel{} = values, %{kinds: kinds}, service) do
    cond do
      service != :records ->
        {:error, "Add a category in #{D4H.service_name(service)}."}

      taken = taken(kinds, nil, values.title) ->
        {:error, :title, taken_text(taken)}

      true ->
        {:ok,
         %ChangeSetRow{
           action: :create_equipment_kind,
           old_value: %{},
           new_value: %{"title" => values.title, "item_type" => values.item_type}
         }}
    end
  end

  @doc "`{:ok, kind}`, `{:error, changeset}` for the form, or `{:error, text}`."
  def rename(%Team{} = team, %EquipmentKind{} = kind, params, %User{} = user, now) do
    true = kind.team_id == team.id

    with {:ok, %{title: title}, changeset} <- EquipmentNameFormViewModel.check(params, :category) do
      kind
      |> plan_rename(title, EquipmentSettings.lists(team))
      |> apply_rename(kind, changeset, {team, user, now})
    end
  end

  defp apply_rename(:unchanged, kind, _changeset, _context), do: {:ok, kind}

  defp apply_rename({:ok, row}, kind, _changeset, {team, user, now}) do
    with {:ok, _rows} <- ApplyEquipmentListRows.call(team, user, [row], now),
         do: {:ok, EquipmentKind.get_by_d4h_id(team, kind.d4h_kind_id)}
  end

  defp apply_rename(refused, _kind, changeset, _context), do: refused(refused, changeset)

  @doc """
  What renaming `kind` to `title` does: `:unchanged`, `{:ok, row}`, `{:error, :title,
  text}` for a taken name, or `{:error, text}` for the organization's.
  """
  def plan_rename(%EquipmentKind{} = kind, title, %{kinds: kinds}) do
    cond do
      kind.organization_owned ->
        {:error, owned_text(kind.title)}

      taken = taken(kinds, kind, title) ->
        {:error, :title, taken_text(taken)}

      kind.title == title ->
        :unchanged

      true ->
        {:ok,
         %ChangeSetRow{
           action: :rename_equipment_kind,
           d4h_record_id: kind.d4h_kind_id,
           old_value: %{"title" => kind.title},
           new_value: %{"title" => title}
         }}
    end
  end

  defp taken(kinds, kind, title) do
    Enum.find(kinds, fn other ->
      (kind == nil or other.d4h_kind_id != kind.d4h_kind_id) and
        EquipmentItem.same_name?(other.title, title)
    end)
  end

  defp taken_text(kind), do: "Another category is called #{kind.title}."

  @doc "Why `kind` can't be deleted, or nil: `:in_use` or `:owned`."
  def delete_blocker(%EquipmentKind{} = kind, %{items: items}) do
    cond do
      kind.organization_owned -> :owned
      Enum.any?(items, &(&1.d4h_kind_id == kind.d4h_kind_id)) -> :in_use
      true -> nil
    end
  end

  @doc "The row that deletes `kind`, `{:ok, row}`, or `{:error, text}`."
  def plan_delete(%EquipmentKind{} = kind, lists) do
    case delete_blocker(kind, lists) do
      nil ->
        {:ok,
         %ChangeSetRow{
           action: :delete_equipment_kind,
           d4h_record_id: kind.d4h_kind_id,
           old_value: %{"title" => kind.title},
           new_value: %{}
         }}

      :in_use ->
        count = Enum.count(lists.items, &(&1.d4h_kind_id == kind.d4h_kind_id))
        fix = "Give each item another category first."
        {:error, EquipmentSettings.in_use_text(kind.title, count, fix)}

      :owned ->
        {:error, owned_text(kind.title)}
    end
  end

  def delete(%Team{} = team, %EquipmentKind{} = kind, %User{} = user, now) do
    true = kind.team_id == team.id

    with {:ok, row} <- plan_delete(kind, EquipmentSettings.lists(team)),
         {:ok, _rows} <- ApplyEquipmentListRows.call(team, user, [row], now),
         do: :ok
  end

  defp owned_text(title), do: "#{title} belongs to your organization. Change it there."
end
