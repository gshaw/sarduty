defmodule App.Repo.Migrations.AddWeeklyOffCallTimes do
  use Ecto.Migration

  # A table of its own: the release before this one goes on copying D4H's list to
  # `off_call_times` while a deploy runs, and would add each time here a second time. The
  # deploy after this one drops that table, which nothing reads from here on.
  def up do
    create table(:member_off_call_times) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :created_by_user_id, references(:users, on_delete: :nilify_all)
      add :type, :text, null: false
      add :starts_at, :utc_datetime
      add :ends_at, :utc_datetime
      add :days, :map
      add :start_time, :time
      add :finish_time, :time
      add :last_on, :date
      add :skipped_on, :map, null: false, default: fragment("'[]'::jsonb")
      add :note, :text
      add :d4h_repeat_id, :bigint
      add :changed_at, :utc_datetime
      add :removed_at, :utc_datetime

      timestamps(type: :utc_datetime_usec)
    end

    create index(:member_off_call_times, [:team_id])
    create index(:member_off_call_times, [:member_id])
    create index(:member_off_call_times, [:created_by_user_id])

    create constraint(:member_off_call_times, :member_off_call_times_one_kind,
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
          {"member_off_call_times", "team_id"},
          {"member_off_call_times", "member_id"},
          {"member_off_call_times", "created_by_user_id"},
          {"d4h_off_call_lists", "team_id"},
          {"d4h_off_call_lists", "member_id"}
        ] do
      execute(
        "ALTER TABLE #{table} ALTER CONSTRAINT #{table}_#{column}_fkey DEFERRABLE INITIALLY IMMEDIATE"
      )
    end

    execute("""
    INSERT INTO member_off_call_times
      (team_id, member_id, type, starts_at, ends_at, note, d4h_repeat_id, inserted_at, updated_at)
    SELECT team_id, member_id, type, starts_at, ends_at, note, d4h_repeat_id, inserted_at, updated_at
    FROM off_call_times
    ORDER BY id
    """)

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

  def down do
    drop table(:d4h_off_call_lists)
    drop table(:member_off_call_times)
  end
end
