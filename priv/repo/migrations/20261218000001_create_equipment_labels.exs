defmodule App.Repo.Migrations.CreateEquipmentLabels do
  use Ecto.Migration

  # Item labels (#1224): a team admin prints a run of codes on a sheet, and each code is
  # the team's until an item has it. `code_key` is the code as a scan matches it
  # (EquipmentItem.code_key/1), unique on the team, so two prints at once never get the
  # same code. A run keeps the prefix and first number it was asked for, as typed, so the
  # next print carries on from it.
  def change do
    create table(:equipment_label_runs) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :nilify_all)
      add :prefix, :text, null: false
      add :first_number, :text, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create index(:equipment_label_runs, [:team_id])
    create index(:equipment_label_runs, [:user_id])

    create table(:equipment_labels) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false

      add :equipment_label_run_id, references(:equipment_label_runs, on_delete: :delete_all),
        null: false

      add :code, :text, null: false
      add :code_key, :text, null: false
    end

    create unique_index(:equipment_labels, [:team_id, :code_key])
    create index(:equipment_labels, [:equipment_label_run_id])

    # Delete team and Restore team fill tables in any order, as the baseline says.
    execute(
      """
      DO $$
      DECLARE fk record;
      BEGIN
        FOR fk IN
          SELECT conrelid::regclass AS tbl, conname FROM pg_constraint
          WHERE contype = 'f' AND NOT condeferrable
            AND conrelid::regclass::text IN ('equipment_label_runs', 'equipment_labels')
        LOOP
          EXECUTE format('ALTER TABLE %s ALTER CONSTRAINT %I DEFERRABLE INITIALLY IMMEDIATE', fk.tbl, fk.conname);
        END LOOP;
      END $$
      """,
      ""
    )
  end
end
