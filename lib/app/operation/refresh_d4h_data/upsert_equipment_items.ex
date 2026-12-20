defmodule App.Operation.RefreshD4HData.UpsertEquipmentItems do
  import Ecto.Query

  alias App.Adapter.D4H
  alias App.Adapter.FileStore
  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentKind
  alias App.Model.EquipmentModel
  alias App.Model.EquipmentPlace
  alias App.Model.EquipmentProblem
  alias App.Model.EquipmentRetiredReason
  alias App.Model.Member
  alias App.Model.RecordFile
  alias App.Operation.RecordD4HChanges
  alias App.Operation.RefreshD4HData.Progress
  alias App.Operation.RefreshD4HData.StaleRows
  alias App.Repo

  require Logger

  # D4H answers these for a team without its equipment module, and SAR Duty Records has
  # no equipment. Either way the team has none to copy, which isn't a failed refresh.
  @no_equipment [403, 404]

  def call(d4h, team, progress) do
    case fetch(d4h) do
      {:ok, %{items: items} = equipment} ->
        progress = Progress.update_stage(progress, "Equipment", length(items))
        copy(team.id, equipment)
        {length(items), Progress.add_page(progress, length(items))}

      :none ->
        {0, progress}
    end
  end

  @doc """
  Saves `equipment`, as D4H.fetch_equipment/1 read all of it, over the team's copy. An
  equipment batch (#1224) reads and copies it itself, before it sends and after.
  """
  def copy(team_id, %{items: items} = equipment) do
    replace_lists(team_id, equipment, DateTime.utc_now())
    members = member_ids(team_id)
    existing = existing(team_id)
    Enum.each(items, &upsert(team_id, &1, members, existing))
    delete_stale(team_id, MapSet.new(items, & &1.d4h_equipment_id))
    EquipmentProblem.close_moved(team_id, DateTime.utc_now())
  end

  @doc "Runs `fetch`, or `:none` when the team has no equipment in D4H."
  def no_equipment(fetch) do
    {:ok, fetch.()}
  rescue
    error in D4H.Error ->
      if error.status in @no_equipment, do: :none, else: reraise(error, __STACKTRACE__)
  end

  # Every list is read inside no_equipment/1, so a 404 from one SAR Duty Records doesn't
  # serve yet skips the whole copy rather than half of it.
  defp fetch(d4h), do: no_equipment(fn -> D4H.fetch_equipment(d4h) end)

  @lists [
    {:brands, EquipmentBrand, :d4h_brand_id, [:title, :organization_owned]},
    {:models, EquipmentModel, :d4h_model_id, [:d4h_brand_id, :title, :organization_owned]},
    {:kinds, EquipmentKind, :d4h_kind_id,
     [:title, :item_type, :d4h_category_id, :organization_owned]},
    {:places, EquipmentPlace, :d4h_location_id, [:title]},
    {:retired_reasons, EquipmentRetiredReason, :d4h_retired_reason_id, [:title]}
  ]

  defp replace_lists(team_id, equipment, now) do
    Repo.transaction(fn ->
      for {list, schema, id_field, fields} <- @lists,
          do: replace(team_id, Map.fetch!(equipment, list), schema, id_field, fields, now)
    end)
  end

  defp replace(team_id, records, schema, id_field, fields, now) do
    rows =
      records
      |> Enum.uniq_by(&Map.fetch!(&1, id_field))
      |> Enum.map(fn record ->
        record
        |> Map.take([id_field | fields])
        |> Map.merge(%{team_id: team_id, inserted_at: now, updated_at: now})
      end)

    for chunk <- Enum.chunk_every(rows, 1000) do
      Repo.insert_all(schema, chunk,
        on_conflict: {:replace, [:updated_at | fields]},
        conflict_target: [:team_id, id_field]
      )
    end

    ids = Enum.map(rows, &Map.fetch!(&1, id_field))
    stale = where(schema, [r], r.team_id == ^team_id and field(r, ^id_field) not in ^ids)
    if schema == EquipmentModel, do: delete_model_files(team_id, stale)
    Repo.delete_all(stale)
  end

  # A model D4H no longer lists takes its files with it (#1184 R46). A merge in D4H's own
  # pages looks the same to the refresh, so the files of the model that went go too.
  defp delete_model_files(team_id, stale) do
    model_ids = stale |> select([m], m.id) |> Repo.all()
    team_id |> RecordFile.on_models(model_ids) |> RecordFile.delete_all()
  end

  # An item D4H deleted takes its usages, its place in templates, and its history with it:
  # nothing shows the history of an item that has no page. Its files go too, queued in the
  # same transaction (#1184 R46), and its problems' photos. Delete item on its page lands
  # here, after its sync.
  def delete_stale(team_id, synced_d4h_ids) do
    stale_ids =
      EquipmentItem
      |> where([i], i.team_id == ^team_id)
      |> StaleRows.ids(:d4h_equipment_id, synced_d4h_ids)

    {:ok, {count, _}} =
      Repo.transaction(fn ->
        team_id |> RecordFile.on_items(stale_ids) |> RecordFile.delete_all()
        stale_ids |> EquipmentProblem.photo_keys() |> FileStore.delete_later()
        EquipmentItem |> where([i], i.id in ^stale_ids) |> Repo.delete_all()
      end)

    if count > 0, do: Logger.info("Deleted #{count} stale equipment items for team #{team_id}")
  end

  defp upsert(team_id, item, members, existing) do
    params =
      item
      |> Map.from_struct()
      |> Map.take(EquipmentItem.fields())
      |> Map.merge(%{
        team_id: team_id,
        member_id: item.d4h_member_id && members[item.d4h_member_id]
      })

    record = existing[item.d4h_equipment_id]

    saved =
      (record || %EquipmentItem{})
      |> EquipmentItem.build_changeset(params)
      |> Repo.insert_or_update!()

    RecordD4HChanges.record(:equipment_item, record, saved)
  end

  defp existing(team_id) do
    EquipmentItem
    |> where([i], i.team_id == ^team_id)
    |> Repo.all()
    |> Map.new(&{&1.d4h_equipment_id, &1})
  end

  defp member_ids(team_id) do
    Member
    |> where([m], m.team_id == ^team_id)
    |> select([m], {m.d4h_member_id, m.id})
    |> Repo.all()
    |> Map.new()
  end
end
