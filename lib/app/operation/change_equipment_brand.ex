defmodule App.Operation.ChangeEquipmentBrand do
  @moduledoc """
  A team admin renames or deletes one of the team's equipment brands (#1149), on D4H or
  SAR Duty Records. Renaming onto another brand's name, ignoring case, merges into that
  brand: its items move there, a model of a name both brands have joins the other
  brand's, and the renamed brand goes. Deleting takes the brand's unused models first,
  since both services refuse a brand with models. Neither touches a brand or model the
  team's organization owns.

  D4H's brand merge moves models over as they are, leaving two of one name, so on D4H
  each shared model merges into the other brand's first, then the brand (AS3, tried on
  South Fraser 2026-12-07). Records' brand merge joins them itself, and refuses a model
  merge across brands, so it gets the brand merge alone.

  plan_rename/4 and plan_delete/2 are pure; App.Operation.ApplyEquipmentListRows sends
  their rows and writes the copy.
  """

  alias App.Accounts.User
  alias App.Adapter.D4H
  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentItem
  alias App.Model.Team
  alias App.Operation.ApplyEquipmentListRows
  alias App.ViewData.EquipmentSettings
  alias App.ViewModel.EquipmentNameFormViewModel
  alias Service.NameSort

  @doc """
  Renames `brand` from the form's `params`. `warned_id` is the D4H id of the brand the
  form's merge warning named, or nil: a merge goes only into that brand.

  `{:ok, :renamed, brand}`, `{:ok, :merged, destination}`, `{:ok, :unchanged, brand}`,
  `{:warn, changeset}` when what saving does changed since the form last showed it, so
  nothing was sent, `{:error, changeset}` for the form, or `{:error, text}`.
  """
  def rename(%Team{} = team, %EquipmentBrand{} = brand, params, warned_id, %User{} = user, now) do
    true = brand.team_id == team.id

    with {:ok, %{title: title}, changeset} <- EquipmentNameFormViewModel.check(params, :brand) do
      brand
      |> plan_rename(title, EquipmentSettings.lists(team), D4H.service(team))
      |> apply_rename(brand, changeset, warned_id, {team, user, now})
    end
  end

  defp apply_rename(:unchanged, brand, _changeset, _warned_id, _context),
    do: {:ok, :unchanged, brand}

  defp apply_rename({:error, text}, _brand, changeset, _warned_id, _context),
    do: {:error, EquipmentNameFormViewModel.name_error(changeset, text)}

  defp apply_rename({:rename, rows}, brand, _changeset, nil, context),
    do: send_rows(context, rows, {:renamed, brand.d4h_brand_id})

  defp apply_rename({:merge, %{d4h_brand_id: id}, rows}, _brand, _changeset, id, context),
    do: send_rows(context, rows, {:merged, id})

  defp apply_rename(_plan, _brand, changeset, _warned_id, _context), do: {:warn, changeset}

  defp send_rows({team, user, now}, rows, {result, d4h_brand_id}) do
    with {:ok, _rows} <- ApplyEquipmentListRows.call(team, user, rows, now),
         do: {:ok, result, EquipmentBrand.get_by_d4h_id(team, d4h_brand_id)}
  end

  @doc """
  The other brand renaming `brand` to `title` would merge into, or nil: one of that
  name ignoring case. Changing only the case of its own name is a rename.
  """
  def merge_target(%EquipmentBrand{} = brand, title, %{brands: brands}) do
    Enum.find(brands, fn other ->
      other.d4h_brand_id != brand.d4h_brand_id and EquipmentItem.same_name?(other.title, title)
    end)
  end

  @doc """
  What renaming `brand` to `title` does, on a team whose records are in `service`:
  `:unchanged`, `{:rename, rows}`, `{:merge, destination, rows}`, or `{:error, text}`
  when it would change one of the organization's brands or models.
  """
  def plan_rename(%EquipmentBrand{} = brand, title, lists, service) do
    destination = merge_target(brand, title, lists)

    cond do
      brand.organization_owned ->
        {:error, owned_text(brand.title)}

      destination == nil and brand.title == title ->
        :unchanged

      destination == nil ->
        {:rename, [rename_row(brand, title)]}

      destination.organization_owned ->
        {:error, "#{destination.title} belongs to your organization. Choose another name."}

      true ->
        plan_merge(brand, destination, lists, service)
    end
  end

  defp plan_merge(brand, destination, lists, service) do
    pairs = shared_models(brand, destination, lists)

    if owned_model?(brand, lists) or
         Enum.any?(pairs, fn {_origin, shared} -> shared.organization_owned end) do
      {:error,
       "A model of #{brand.title} or #{destination.title} belongs to your organization. Choose another name."}
    else
      model_rows = if service == :d4h, do: Enum.map(pairs, &model_merge_row/1), else: []
      {:merge, destination, Enum.concat(model_rows, [brand_merge_row(brand, destination)])}
    end
  end

  defp owned_model?(brand, lists),
    do: brand |> models_of(lists) |> Enum.any?(& &1.organization_owned)

  @doc """
  `brand`'s models whose name `destination` has too, ignoring case, by name: `[{model,
  destination's model}]`.
  """
  def shared_models(%EquipmentBrand{} = brand, %EquipmentBrand{} = destination, lists) do
    kept = models_of(destination, lists)

    brand
    |> models_of(lists)
    |> Enum.flat_map(fn model ->
      case Enum.find(kept, &EquipmentItem.same_name?(&1.title, model.title)) do
        nil -> []
        shared -> [{model, shared}]
      end
    end)
  end

  defp models_of(brand, %{models: models}),
    do:
      models
      |> Enum.filter(&(&1.d4h_brand_id == brand.d4h_brand_id))
      |> NameSort.by_title()

  @doc """
  The form's warning for a rename onto `destination`'s name: what saving moves, merges,
  and deletes (R9).
  """
  def merge_warning(%EquipmentBrand{} = brand, %EquipmentBrand{} = destination, lists) do
    count = Enum.count(lists.items, &(&1.d4h_brand_id == brand.d4h_brand_id))
    items = Service.Format.count(count, one: "%d item", many: "%d items")

    joins =
      for {model, shared} <- shared_models(brand, destination, lists),
          do: " Its #{model.title} joins #{destination.title}'s #{shared.title}."

    "#{destination.title} is already a brand. Saving moves #{brand.title}'s #{items} to " <>
      "#{destination.title} and deletes #{brand.title}.#{Enum.join(joins)}"
  end

  @doc """
  Why `brand` can't be deleted, or nil: an item has it (`:in_use`), or it or one of its
  models is the organization's (`:owned`).
  """
  def delete_blocker(%EquipmentBrand{} = brand, lists) do
    cond do
      brand.organization_owned or owned_model?(brand, lists) ->
        :owned

      Enum.any?(lists.items, &(&1.d4h_brand_id == brand.d4h_brand_id)) ->
        :in_use

      true ->
        nil
    end
  end

  @doc """
  The rows that delete `brand`: each of its models, then the brand. `{:ok, rows}` or
  `{:error, text}` when it has items or is the organization's.
  """
  def plan_delete(%EquipmentBrand{} = brand, lists) do
    case delete_blocker(brand, lists) do
      nil ->
        rows =
          brand
          |> models_of(lists)
          |> Enum.map(&model_delete_row(&1, brand))
          |> Enum.concat([brand_delete_row(brand)])

        {:ok, rows}

      :in_use ->
        count = Enum.count(lists.items, &(&1.d4h_brand_id == brand.d4h_brand_id))
        fix = "Rename it to another brand's name to merge the two."
        {:error, EquipmentSettings.in_use_text(brand.title, count, fix)}

      :owned ->
        {:error, owned_text(brand.title)}
    end
  end

  def delete(%Team{} = team, %EquipmentBrand{} = brand, %User{} = user, now) do
    true = brand.team_id == team.id

    with {:ok, rows} <- plan_delete(brand, EquipmentSettings.lists(team)),
         {:ok, _rows} <- ApplyEquipmentListRows.call(team, user, rows, now),
         do: :ok
  end

  defp owned_text(title), do: "#{title} belongs to your organization. Change it there."

  defp model_delete_row(model, brand) do
    %ChangeSetRow{
      action: :delete_equipment_model,
      d4h_record_id: model.d4h_model_id,
      old_value: %{"title" => model.title, "brand" => brand.title},
      new_value: %{}
    }
  end

  defp brand_delete_row(brand) do
    %ChangeSetRow{
      action: :delete_equipment_brand,
      d4h_record_id: brand.d4h_brand_id,
      old_value: %{"title" => brand.title},
      new_value: %{}
    }
  end

  defp rename_row(brand, title) do
    %ChangeSetRow{
      action: :rename_equipment_brand,
      d4h_record_id: brand.d4h_brand_id,
      old_value: %{"title" => brand.title},
      new_value: %{"title" => title}
    }
  end

  defp brand_merge_row(brand, destination) do
    %ChangeSetRow{
      action: :merge_equipment_brand,
      d4h_record_id: brand.d4h_brand_id,
      old_value: %{"title" => brand.title},
      new_value: %{"d4h_destination_id" => destination.d4h_brand_id, "title" => destination.title}
    }
  end

  defp model_merge_row({model, shared}) do
    %ChangeSetRow{
      action: :merge_equipment_model,
      d4h_record_id: model.d4h_model_id,
      old_value: %{"title" => model.title},
      new_value: %{"d4h_destination_id" => shared.d4h_model_id, "title" => shared.title}
    }
  end
end
