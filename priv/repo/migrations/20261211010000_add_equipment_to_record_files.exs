defmodule App.Repo.Migrations.AddEquipmentToRecordFiles do
  use Ecto.Migration

  # Files on equipment (#1184 Part 3): a file is on exactly one record, an activity, an
  # equipment item, or an equipment model. SQLite changes no column's NOT NULL in place,
  # so the table is rebuilt, as ecto_sqlite3 would make it, with the rule as a CHECK.
  # cspell:ignore fkey
  def up do
    execute """
    CREATE TABLE record_files_next (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      team_id INTEGER NOT NULL CONSTRAINT record_files_team_id_fkey REFERENCES teams(id) ON DELETE CASCADE,
      activity_id INTEGER CONSTRAINT record_files_activity_id_fkey REFERENCES activities(id) ON DELETE CASCADE,
      equipment_item_id INTEGER CONSTRAINT record_files_equipment_item_id_fkey REFERENCES equipment_items(id) ON DELETE CASCADE,
      equipment_model_id INTEGER CONSTRAINT record_files_equipment_model_id_fkey REFERENCES equipment_models(id) ON DELETE CASCADE,
      name TEXT NOT NULL,
      kind TEXT NOT NULL,
      content_type TEXT NOT NULL,
      size INTEGER NOT NULL,
      pages INTEGER,
      width INTEGER,
      height INTEGER,
      preview INTEGER DEFAULT false NOT NULL,
      file_token TEXT NOT NULL,
      admins_only INTEGER DEFAULT false NOT NULL,
      member_id INTEGER CONSTRAINT record_files_member_id_fkey REFERENCES members(id) ON DELETE SET NULL,
      added_by_user_id INTEGER CONSTRAINT record_files_added_by_user_id_fkey REFERENCES users(id) ON DELETE SET NULL,
      inserted_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      CONSTRAINT record_files_one_record CHECK (
        (activity_id IS NOT NULL) + (equipment_item_id IS NOT NULL) + (equipment_model_id IS NOT NULL) = 1
      )
    )
    """

    execute """
    INSERT INTO record_files_next
      (id, team_id, activity_id, name, kind, content_type, size, pages, width, height, preview,
       file_token, admins_only, member_id, added_by_user_id, inserted_at, updated_at)
    SELECT id, team_id, activity_id, name, kind, content_type, size, pages, width, height,
           preview, file_token, admins_only, member_id, added_by_user_id, inserted_at, updated_at
    FROM record_files
    """

    execute "DROP TABLE record_files"
    execute "ALTER TABLE record_files_next RENAME TO record_files"
    create index(:record_files, [:team_id, :activity_id])
    create index(:record_files, [:team_id, :equipment_item_id])
    create index(:record_files, [:team_id, :equipment_model_id])
  end

  # Back to activities only. An equipment file's row goes; its stored files stay, as
  # nothing names them any more.
  def down do
    execute """
    CREATE TABLE record_files_down (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      team_id INTEGER NOT NULL CONSTRAINT record_files_team_id_fkey REFERENCES teams(id) ON DELETE CASCADE,
      activity_id INTEGER NOT NULL CONSTRAINT record_files_activity_id_fkey REFERENCES activities(id) ON DELETE CASCADE,
      name TEXT NOT NULL,
      kind TEXT NOT NULL,
      content_type TEXT NOT NULL,
      size INTEGER NOT NULL,
      pages INTEGER,
      width INTEGER,
      height INTEGER,
      preview INTEGER DEFAULT false NOT NULL,
      file_token TEXT NOT NULL,
      admins_only INTEGER DEFAULT false NOT NULL,
      member_id INTEGER CONSTRAINT record_files_member_id_fkey REFERENCES members(id) ON DELETE SET NULL,
      added_by_user_id INTEGER CONSTRAINT record_files_added_by_user_id_fkey REFERENCES users(id) ON DELETE SET NULL,
      inserted_at TEXT NOT NULL,
      updated_at TEXT NOT NULL
    )
    """

    execute """
    INSERT INTO record_files_down
    SELECT id, team_id, activity_id, name, kind, content_type, size, pages, width, height,
           preview, file_token, admins_only, member_id, added_by_user_id, inserted_at, updated_at
    FROM record_files
    WHERE activity_id IS NOT NULL
    """

    execute "DROP TABLE record_files"
    execute "ALTER TABLE record_files_down RENAME TO record_files"
    create index(:record_files, [:team_id, :activity_id])
  end
end
