defmodule App.Repo.Migrations.AddOnCall do
  use Ecto.Migration

  def change do
    alter table(:teams) do
      add :on_call_enabled, :boolean, default: false, null: false
      add :d4h_on_call, :boolean
    end

    alter table(:members) do
      add :starts_off_call, :boolean, default: false, null: false
    end

    create table(:off_call_times) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :type, :text, null: false
      add :starts_at, :utc_datetime, null: false
      add :ends_at, :utc_datetime, null: false
      add :note, :text
      add :d4h_duty_id, :bigint, null: false
      add :d4h_repeat_id, :bigint

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:off_call_times, [:team_id, :d4h_duty_id])
    create index(:off_call_times, [:member_id])

    # `references/2` can't say it, and App.SchemaTest asks it of every foreign key.
    for column <- ~w(team_id member_id) do
      execute(
        "ALTER TABLE off_call_times ALTER CONSTRAINT off_call_times_#{column}_fkey DEFERRABLE INITIALLY IMMEDIATE",
        ""
      )
    end
  end
end
