defmodule App.Operation.ApplyEquipmentListRows do
  @moduledoc """
  Sends Equipment settings' rows (#1149): a brand's, model's, place's, or category's
  rename, merge, delete, or add, as one change set through App.Operation.ApplyEdit, and
  writes the copy after each row that applied, from the plan. The service answers with
  the one record it wrote, the 10-minute sync doesn't watch these lists, and a rename may
  not change an item's `updatedAt`, so nothing else would. A row that fails stops the
  rest (App.Operation.ApplyChangeSet), so the copy shows what changed and a second try
  plans from there.
  """

  import Ecto.Query

  alias App.Accounts.User
  alias App.Adapter.D4H
  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentKind
  alias App.Model.EquipmentModel
  alias App.Model.EquipmentPlace
  alias App.Model.RecordFile
  alias App.Model.Team
  alias App.Operation.ApplyEdit
  alias App.Repo

  @doc """
  `{:ok, rows}` with each row as recorded, or `{:error, text}`: the first failed row's
  error, after the copy took the rows before it.
  """
  def call(%Team{} = team, %User{} = user, [_ | _] = rows, now) do
    with {:ok, recorded} <-
           ApplyEdit.call_rows(team, user, rows, now, recorded: &copy_applied(team, &1)) do
      case Enum.find(recorded, &(&1.status != :applied)) do
        nil -> {:ok, recorded}
        failed -> {:error, failed.error}
      end
    end
  end

  defp copy_applied(team, %ChangeSetRow{status: :applied} = row), do: update_copy!(team, row)
  defp copy_applied(_team, _row), do: nil

  def update_copy!(%Team{} = team, %ChangeSetRow{} = row) do
    {:ok, result} = Repo.transaction(fn -> copy(team.id, row) end)
    result
  end

  defp copy(team_id, %ChangeSetRow{action: :rename_equipment_brand} = row) do
    title = row.new_value["title"]
    team_id |> brand_query(row.d4h_record_id) |> Repo.update_all(set: [title: title])
    team_id |> items(d4h_brand_id: row.d4h_record_id) |> Repo.update_all(set: [brand: title])
  end

  defp copy(team_id, %ChangeSetRow{action: :rename_equipment_model} = row) do
    title = row.new_value["title"]
    team_id |> model_query(row.d4h_record_id) |> Repo.update_all(set: [title: title])
    team_id |> items(d4h_model_id: row.d4h_record_id) |> Repo.update_all(set: [model: title])
  end

  defp copy(team_id, %ChangeSetRow{action: :rename_equipment_place} = row) do
    title = row.new_value["title"]

    EquipmentPlace
    |> where([p], p.team_id == ^team_id and p.d4h_location_id == ^row.d4h_record_id)
    |> Repo.update_all(set: [title: title])

    team_id
    |> items(d4h_location_id: row.d4h_record_id)
    |> Repo.update_all(set: [location_title: title])
  end

  defp copy(team_id, %ChangeSetRow{action: :rename_equipment_kind} = row) do
    title = row.new_value["title"]
    team_id |> kind_query(row.d4h_record_id) |> Repo.update_all(set: [title: title])
    team_id |> items(d4h_kind_id: row.d4h_record_id) |> Repo.update_all(set: [kind: title])
  end

  defp copy(team_id, %ChangeSetRow{action: :delete_equipment_brand} = row),
    do: team_id |> brand_query(row.d4h_record_id) |> Repo.delete_all()

  # A model's files go with it (#1184 R46), Delete brand's unused models' too.
  defp copy(team_id, %ChangeSetRow{action: :delete_equipment_model} = row) do
    model_ids = team_id |> model_query(row.d4h_record_id) |> select([m], m.id) |> Repo.all()
    team_id |> RecordFile.on_models(model_ids) |> RecordFile.delete_all()
    team_id |> model_query(row.d4h_record_id) |> Repo.delete_all()
  end

  defp copy(team_id, %ChangeSetRow{action: :delete_equipment_place} = row) do
    EquipmentPlace
    |> where([p], p.team_id == ^team_id and p.d4h_location_id == ^row.d4h_record_id)
    |> Repo.delete_all()
  end

  defp copy(team_id, %ChangeSetRow{action: :delete_equipment_kind} = row),
    do: team_id |> kind_query(row.d4h_record_id) |> Repo.delete_all()

  defp copy(team_id, %ChangeSetRow{action: :merge_equipment_model} = row) do
    destination = team_id |> model_query(row.new_value["d4h_destination_id"]) |> Repo.one!()
    merge_model(team_id, row.d4h_record_id, destination)
  end

  # On D4H the plan merged the shared models first (AS3), so none is left to join.
  defp copy(team_id, %ChangeSetRow{action: :merge_equipment_brand} = row) do
    origin_id = row.d4h_record_id
    destination = team_id |> brand_query(row.new_value["d4h_destination_id"]) |> Repo.one!()
    models = EquipmentModel |> where([m], m.team_id == ^team_id) |> Repo.all()
    {origin_models, others} = Enum.split_with(models, &(&1.d4h_brand_id == origin_id))
    kept = Enum.filter(others, &(&1.d4h_brand_id == destination.d4h_brand_id))

    Enum.each(origin_models, &join_model(team_id, &1, kept, destination))

    team_id
    |> items(d4h_brand_id: origin_id)
    |> Repo.update_all(set: [d4h_brand_id: destination.d4h_brand_id, brand: destination.title])

    team_id |> brand_query(origin_id) |> Repo.delete_all()
  end

  defp copy(
         team_id,
         %ChangeSetRow{action: :create_equipment_kind, answer: %D4H.EquipmentKind{}} = row
       ) do
    kind = row.answer
    now = DateTime.utc_now()

    Repo.insert!(
      %EquipmentKind{
        team_id: team_id,
        d4h_kind_id: kind.d4h_kind_id,
        title: kind.title || row.new_value["title"],
        item_type: kind.item_type || row.new_value["item_type"],
        d4h_category_id: kind.d4h_category_id,
        organization_owned: false,
        inserted_at: now,
        updated_at: now
      },
      on_conflict: {:replace, [:title, :item_type, :updated_at]},
      conflict_target: [:team_id, :d4h_kind_id]
    )
  end

  # An answer the adapter couldn't build: the night's refresh copies the category.
  defp copy(_team_id, %ChangeSetRow{action: :create_equipment_kind}), do: nil

  defp join_model(team_id, model, kept, destination) do
    case Enum.find(kept, &EquipmentItem.same_name?(&1.title, model.title)) do
      nil ->
        team_id
        |> model_query(model.d4h_model_id)
        |> Repo.update_all(set: [d4h_brand_id: destination.d4h_brand_id])

      shared ->
        merge_model(team_id, model.d4h_model_id, shared)
    end
  end

  # A model merge moves the origin's items and files to the destination, under its
  # brand, as D4H does across brands, and deletes the origin.
  defp merge_model(team_id, origin_id, %EquipmentModel{} = destination) do
    brand = team_id |> brand_query(destination.d4h_brand_id) |> Repo.one()

    for origin <- team_id |> model_query(origin_id) |> Repo.all(),
        do: RecordFile.move_to_model(team_id, origin.id, destination.id)

    team_id
    |> items(d4h_model_id: origin_id)
    |> Repo.update_all(
      set: [
        d4h_model_id: destination.d4h_model_id,
        model: destination.title,
        d4h_brand_id: destination.d4h_brand_id,
        brand: brand && brand.title
      ]
    )

    team_id |> model_query(origin_id) |> Repo.delete_all()
  end

  defp items(team_id, [{field, id}]),
    do: where(EquipmentItem, [i], i.team_id == ^team_id and field(i, ^field) == ^id)

  defp brand_query(team_id, id),
    do: where(EquipmentBrand, [b], b.team_id == ^team_id and b.d4h_brand_id == ^id)

  defp model_query(team_id, id),
    do: where(EquipmentModel, [m], m.team_id == ^team_id and m.d4h_model_id == ^id)

  defp kind_query(team_id, id),
    do: where(EquipmentKind, [k], k.team_id == ^team_id and k.d4h_kind_id == ^id)
end
