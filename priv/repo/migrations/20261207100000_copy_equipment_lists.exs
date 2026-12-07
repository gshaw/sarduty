defmodule App.Repo.Migrations.CopyEquipmentLists do
  use Ecto.Migration

  # A copy of the team's equipment brands, models, kinds, places, and retired reasons
  # (#1149), so pages can list the unused ones and count items by id. The sync replaces
  # each list; nothing points at a row. Forgetting the equipment list head makes the next
  # sync, within 10 minutes, read the equipment whole and fill these, rather than wait for
  # the night's refresh. A team with no saved heads fills them on its first full refresh.
  def up do
    create table(:equipment_brands) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_brand_id, :integer, null: false
      add :title, :string
      add :organization_owned, :boolean, null: false, default: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:equipment_brands, [:team_id, :d4h_brand_id])

    create table(:equipment_models) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_model_id, :integer, null: false
      add :d4h_brand_id, :integer
      add :title, :string
      add :organization_owned, :boolean, null: false, default: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:equipment_models, [:team_id, :d4h_model_id])

    create table(:equipment_kinds) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_kind_id, :integer, null: false
      add :title, :string
      add :item_type, :string
      add :d4h_category_id, :integer
      add :organization_owned, :boolean, null: false, default: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:equipment_kinds, [:team_id, :d4h_kind_id])

    create table(:equipment_places) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_location_id, :integer, null: false
      add :title, :string
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:equipment_places, [:team_id, :d4h_location_id])

    create table(:equipment_retired_reasons) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_retired_reason_id, :integer, null: false
      add :title, :string
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:equipment_retired_reasons, [:team_id, :d4h_retired_reason_id])

    alter table(:equipment_items) do
      add :d4h_brand_id, :integer
      add :d4h_model_id, :integer
      add :d4h_kind_id, :integer
      add :notes, :text
      add :retired_at, :utc_datetime
      add :d4h_retired_reason_id, :integer
    end

    execute """
    UPDATE teams
    SET d4h_sync_state = json_remove(d4h_sync_state, '$.heads.equipment')
    WHERE json_valid(d4h_sync_state)
    """
  end

  # The head comes back on the next sync.
  def down do
    alter table(:equipment_items) do
      remove :d4h_brand_id
      remove :d4h_model_id
      remove :d4h_kind_id
      remove :notes
      remove :retired_at
      remove :d4h_retired_reason_id
    end

    drop table(:equipment_retired_reasons)
    drop table(:equipment_places)
    drop table(:equipment_kinds)
    drop table(:equipment_models)
    drop table(:equipment_brands)
  end
end
