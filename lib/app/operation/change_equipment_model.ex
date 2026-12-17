defmodule App.Operation.ChangeEquipmentModel do
  @moduledoc """
  A team admin renames or deletes one of a brand's models (#1149), as
  App.Operation.ChangeEquipmentBrand does a brand, within its brand: renaming onto
  another model of the same brand merges into it, and a model of that name under
  another brand doesn't count. Both services merge models of one brand the same way.
  """

  alias App.Accounts.User
  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
  alias App.Model.Team
  alias App.Operation.ApplyEquipmentListRows
  alias App.ViewData.EquipmentSettings
  alias App.ViewModel.EquipmentNameFormViewModel

  @doc """
  Renames `model` from the form's `params`, as ChangeEquipmentBrand.rename/6 does a
  brand. `{:ok, :renamed | :merged | :unchanged, model}`, `{:warn, changeset}`,
  `{:error, changeset}`, or `{:error, text}`.
  """
  def rename(%Team{} = team, %EquipmentModel{} = model, params, warned_id, %User{} = user, now) do
    true = model.team_id == team.id

    with {:ok, %{title: title}, changeset} <- EquipmentNameFormViewModel.check(params, :model) do
      model
      |> plan_rename(title, EquipmentSettings.lists(team))
      |> apply_rename(model, changeset, warned_id, {team, user, now})
    end
  end

  defp apply_rename(:unchanged, model, _changeset, _warned_id, _context),
    do: {:ok, :unchanged, model}

  defp apply_rename({:error, text}, _model, changeset, _warned_id, _context),
    do: {:error, EquipmentNameFormViewModel.name_error(changeset, text)}

  defp apply_rename({:rename, row}, model, _changeset, nil, context),
    do: send_row(context, row, {:renamed, model.d4h_model_id})

  defp apply_rename({:merge, %{d4h_model_id: id}, row}, _model, _changeset, id, context),
    do: send_row(context, row, {:merged, id})

  defp apply_rename(_plan, _model, changeset, _warned_id, _context), do: {:warn, changeset}

  defp send_row({team, user, now}, row, {result, d4h_model_id}) do
    with {:ok, _rows} <- ApplyEquipmentListRows.call(team, user, [row], now),
         do: {:ok, result, EquipmentModel.get_by_d4h_id(team, d4h_model_id)}
  end

  @doc "The other model of `model`'s brand renaming it to `title` would merge into, or nil."
  def merge_target(%EquipmentModel{} = model, title, %{models: models}) do
    Enum.find(models, fn other ->
      other.d4h_model_id != model.d4h_model_id and other.d4h_brand_id == model.d4h_brand_id and
        EquipmentItem.same_name?(other.title, title)
    end)
  end

  @doc """
  What renaming `model` to `title` does: `:unchanged`, `{:rename, row}`, `{:merge,
  destination, row}`, or `{:error, text}` when it would change the organization's.
  """
  def plan_rename(%EquipmentModel{} = model, title, lists) do
    destination = merge_target(model, title, lists)

    cond do
      model.organization_owned ->
        {:error, owned_text(model.title)}

      destination == nil and model.title == title ->
        :unchanged

      destination == nil ->
        {:rename,
         %ChangeSetRow{
           action: :rename_equipment_model,
           d4h_record_id: model.d4h_model_id,
           old_value: %{"title" => model.title},
           new_value: %{"title" => title}
         }}

      destination.organization_owned ->
        {:error, "#{destination.title} belongs to your organization. Choose another name."}

      true ->
        {:merge, destination,
         %ChangeSetRow{
           action: :merge_equipment_model,
           d4h_record_id: model.d4h_model_id,
           old_value: %{"title" => model.title},
           new_value: %{
             "d4h_destination_id" => destination.d4h_model_id,
             "title" => destination.title
           }
         }}
    end
  end

  def merge_warning(%EquipmentModel{} = model, %EquipmentModel{} = destination, brand, lists) do
    count = Enum.count(lists.items, &(&1.d4h_model_id == model.d4h_model_id))
    items = Service.Format.count(count, one: "%d item", many: "%d items")

    "#{destination.title} is already a #{brand_title(brand)} model. Saving moves " <>
      "#{model.title}'s #{items} to #{destination.title} and deletes #{model.title}."
  end

  defp brand_title(%EquipmentBrand{title: title}), do: title
  defp brand_title(nil), do: "brand's"

  @doc "Why `model` can't be deleted, or nil: `:in_use` or `:owned`."
  def delete_blocker(%EquipmentModel{} = model, %{items: items}) do
    cond do
      model.organization_owned -> :owned
      Enum.any?(items, &(&1.d4h_model_id == model.d4h_model_id)) -> :in_use
      true -> nil
    end
  end

  @doc "The row that deletes `model`, `{:ok, row}`, or `{:error, text}`."
  def plan_delete(%EquipmentModel{} = model, lists) do
    case delete_blocker(model, lists) do
      nil ->
        {:ok,
         %ChangeSetRow{
           action: :delete_equipment_model,
           d4h_record_id: model.d4h_model_id,
           old_value: %{"title" => model.title},
           new_value: %{}
         }}

      :in_use ->
        count = Enum.count(lists.items, &(&1.d4h_model_id == model.d4h_model_id))
        fix = "Rename it to another model's name to merge the two."
        {:error, EquipmentSettings.in_use_text(model.title, count, fix)}

      :owned ->
        {:error, owned_text(model.title)}
    end
  end

  def delete(%Team{} = team, %EquipmentModel{} = model, %User{} = user, now) do
    true = model.team_id == team.id

    with {:ok, row} <- plan_delete(model, EquipmentSettings.lists(team)),
         {:ok, _rows} <- ApplyEquipmentListRows.call(team, user, [row], now),
         do: :ok
  end

  defp owned_text(title), do: "#{title} belongs to your organization. Change it there."
end
