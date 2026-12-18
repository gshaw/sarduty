defmodule App.Repo.Migrations.CreateEquipmentBatches do
  use Ecto.Migration

  # Equipment batches (#1224): items a crew records on their phones, which a team admin
  # sends to D4H together. Nothing points at the live equipment tables: a batch keeps
  # D4H's ids, so a refresh that deletes a copied item, place, or category never deletes
  # or moves a draft inside it.
  #
  # `equipment_batch_setups` are the new place, groups, and categories the batch adds
  # before its items. Setups, items, and photos each keep how their own write went.
  # `code_key` holds a barcode for the team while its draft is unsent, once a team.
  def change do
    alter table(:teams) do
      add :equipment_batches_enabled, :boolean, null: false, default: false
    end

    create table(:equipment_batches) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :nilify_all)
      add :name, :text, null: false
      add :start_kind, :text, null: false
      add :start_d4h_id, :bigint
      add :start_title, :text, null: false
      add :status, :text, null: false, default: "draft"
      add :version, :integer, null: false, default: 0
      add :send_error, :text
      add :sent_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create index(:equipment_batches, [:team_id])
    create index(:equipment_batches, [:user_id])

    create table(:equipment_batch_members) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :equipment_batch_id, references(:equipment_batches, on_delete: :delete_all), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
    end

    create unique_index(:equipment_batch_members, [:equipment_batch_id, :member_id])
    create index(:equipment_batch_members, [:team_id])
    create index(:equipment_batch_members, [:member_id])

    create table(:equipment_batch_setups) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :equipment_batch_id, references(:equipment_batches, on_delete: :delete_all), null: false
      add :kind, :text, null: false
      add :title, :text, null: false
      add :title_key, :text, null: false
      add :item_type, :text
      add :group_id, references(:equipment_batch_setups, on_delete: :delete_all)
      add :group_d4h_id, :bigint
      add :group_title, :text
      add :outcome, :text, null: false, default: "unsent"
      add :d4h_id, :bigint
      add :failure, :text
      add :change_set_row_id, references(:change_set_rows, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:equipment_batch_setups, [:equipment_batch_id, :kind, :title_key])
    create index(:equipment_batch_setups, [:team_id])
    create index(:equipment_batch_setups, [:group_id])
    create index(:equipment_batch_setups, [:change_set_row_id])

    create table(:equipment_batch_items) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :equipment_batch_id, references(:equipment_batches, on_delete: :delete_all), null: false
      add :parent_id, references(:equipment_batch_items, on_delete: :nothing)
      add :parent_d4h_id, :bigint
      add :user_id, references(:users, on_delete: :nilify_all)
      add :title, :text, null: false
      add :d4h_kind_id, :bigint
      add :category_id, references(:equipment_batch_setups, on_delete: :nilify_all)
      add :barcode, :text
      add :code_key, :text
      add :serial, :text
      add :quantity, :integer, null: false, default: 1
      add :brand, :text
      add :model, :text
      add :expires_on, :date
      add :notes, :text
      add :packed, :boolean, null: false, default: false
      add :run, :text
      add :version, :integer, null: false, default: 1
      add :outcome, :text, null: false, default: "unsent"
      add :d4h_id, :bigint
      add :failure, :text
      add :change_set_row_id, references(:change_set_rows, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create index(:equipment_batch_items, [:equipment_batch_id])
    create unique_index(:equipment_batch_items, [:team_id, :code_key])
    create index(:equipment_batch_items, [:parent_id])
    create index(:equipment_batch_items, [:category_id])
    create index(:equipment_batch_items, [:user_id])
    create index(:equipment_batch_items, [:change_set_row_id])

    create table(:equipment_batch_positions) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :equipment_batch_id, references(:equipment_batches, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :equipment_batch_item_id, references(:equipment_batch_items, on_delete: :nilify_all)
      add :d4h_equipment_id, :bigint
    end

    create unique_index(:equipment_batch_positions, [:equipment_batch_id, :user_id])
    create index(:equipment_batch_positions, [:team_id])
    create index(:equipment_batch_positions, [:user_id])
    create index(:equipment_batch_positions, [:equipment_batch_item_id])

    create table(:equipment_batch_photos) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :equipment_batch_id, references(:equipment_batches, on_delete: :delete_all), null: false

      add :equipment_batch_item_id, references(:equipment_batch_items, on_delete: :nothing),
        null: false

      add :user_id, references(:users, on_delete: :nilify_all)
      add :file_token, :text, null: false
      add :position, :integer, null: false
      add :state, :text, null: false
      add :title, :text
      add :outcome, :text, null: false, default: "unsent"
      add :d4h_document_id, :bigint
      add :failure, :text
      add :change_set_row_id, references(:change_set_rows, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create index(:equipment_batch_photos, [:team_id])
    create index(:equipment_batch_photos, [:equipment_batch_id])
    create index(:equipment_batch_photos, [:equipment_batch_item_id])
    create index(:equipment_batch_photos, [:user_id])
    create index(:equipment_batch_photos, [:change_set_row_id])

    create table(:equipment_batch_flags) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :equipment_batch_id, references(:equipment_batches, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :nilify_all)
      add :d4h_equipment_id, :bigint, null: false
      add :title, :text, null: false
      add :code, :text
      add :recorded_place, :text, null: false
      add :found_place, :text, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:equipment_batch_flags, [:equipment_batch_id, :d4h_equipment_id])
    create index(:equipment_batch_flags, [:team_id])
    create index(:equipment_batch_flags, [:user_id])

    # Delete team and Restore team fill tables in any order, as the baseline says.
    execute(
      """
      DO $$
      DECLARE fk record;
      BEGIN
        FOR fk IN
          SELECT conrelid::regclass AS tbl, conname FROM pg_constraint
          WHERE contype = 'f' AND NOT condeferrable
            AND conrelid::regclass::text LIKE 'equipment_batch%'
        LOOP
          EXECUTE format('ALTER TABLE %s ALTER CONSTRAINT %I DEFERRABLE INITIALLY IMMEDIATE', fk.tbl, fk.conname);
        END LOOP;
      END $$
      """,
      ""
    )
  end
end
