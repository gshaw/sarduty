defmodule App.Repo.Migrations.AddWeeklyOffCallTimes do
  use Ecto.Migration

  # The release before this one reads and writes `d4h_duty_id` while a deploy runs, so it
  # stays, unread from here on, and a later deploy drops it.
  def up do
    alter table(:off_call_times) do
      modify :starts_at, :utc_datetime, null: true
      modify :ends_at, :utc_datetime, null: true
      modify :d4h_duty_id, :bigint, null: true
      add :days, :map
      add :start_time, :time
      add :finish_time, :time
      add :last_on, :date
      add :skipped_on, :map, null: false, default: fragment("'[]'::jsonb")
      add :created_by_user_id, references(:users, on_delete: :nilify_all)
      add :changed_at, :utc_datetime_usec
      add :removed_at, :utc_datetime_usec
    end

    create index(:off_call_times, [:created_by_user_id])

    create constraint(:off_call_times, :off_call_times_one_kind,
             check: """
             (starts_at IS NOT NULL AND ends_at IS NOT NULL
               AND days IS NULL AND start_time IS NULL AND finish_time IS NULL
               AND last_on IS NULL)
             OR (type = 'off' AND starts_at IS NULL AND ends_at IS NULL
               AND days IS NOT NULL AND start_time IS NOT NULL AND finish_time IS NOT NULL
               AND last_on IS NOT NULL AND d4h_repeat_id IS NULL)
             """
           )

    create table(:d4h_off_call_lists) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :times, :map, null: false, default: fragment("'[]'::jsonb")
      add :read_at, :utc_datetime, null: false
      add :last_row_id, :bigint, null: false, default: 0
      add :interrupted, :boolean, null: false, default: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:d4h_off_call_lists, [:member_id])
    create index(:d4h_off_call_lists, [:team_id])

    # `references/2` can't say it, and App.SchemaTest asks it of every foreign key.
    for {table, column} <- [
          {"off_call_times", "created_by_user_id"},
          {"d4h_off_call_lists", "team_id"},
          {"d4h_off_call_lists", "member_id"}
        ] do
      execute(
        "ALTER TABLE #{table} ALTER CONSTRAINT #{table}_#{column}_fkey DEFERRABLE INITIALLY IMMEDIATE"
      )
    end

    # Until now every row was a copy of D4H's, so together they are what D4H had last time.
    execute("""
    INSERT INTO d4h_off_call_lists
      (team_id, member_id, times, read_at, inserted_at, updated_at)
    SELECT team_id, member_id,
      jsonb_agg(jsonb_build_object(
        'type', type,
        'starts_at', to_char(starts_at, 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
        'ends_at', to_char(ends_at, 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
        'note', note,
        'd4h_repeat_id', d4h_repeat_id
      ) ORDER BY starts_at, id),
      date_trunc('second', now() AT TIME ZONE 'UTC'),
      now() AT TIME ZONE 'UTC', now() AT TIME ZONE 'UTC'
    FROM off_call_times
    WHERE ends_at > now() AT TIME ZONE 'UTC'
    GROUP BY team_id, member_id
    """)
  end

  # The release before this one has no place for a weekly time, or one D4H never had. The
  # next sync copies D4H's again.
  def down do
    drop table(:d4h_off_call_lists)
    drop constraint(:off_call_times, :off_call_times_one_kind)

    execute("DELETE FROM off_call_times WHERE d4h_duty_id IS NULL OR removed_at IS NOT NULL")

    alter table(:off_call_times) do
      remove :days
      remove :start_time
      remove :finish_time
      remove :last_on
      remove :skipped_on
      remove :created_by_user_id
      remove :changed_at
      remove :removed_at
      modify :starts_at, :utc_datetime, null: false
      modify :ends_at, :utc_datetime, null: false
      modify :d4h_duty_id, :bigint, null: false
    end
  end
end
