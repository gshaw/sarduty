defmodule App.Repo.Migrations.CreateRecordFiles do
  use Ecto.Migration

  # Files (#1184): photos and documents a team keeps on a record, an activity for now.
  # The bytes are in the file store under `file_token` (docs/files.md); the row has what
  # the pages show and who sees it. `files_enabled` is the team's switch on Features.
  def change do
    create table(:record_files) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :activity_id, references(:activities, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :kind, :string, null: false
      add :content_type, :string, null: false
      add :size, :integer, null: false
      add :pages, :integer
      add :width, :integer
      add :height, :integer
      add :preview, :boolean, null: false, default: false
      add :file_token, :string, null: false
      add :admins_only, :boolean, null: false, default: false
      add :member_id, references(:members, on_delete: :nilify_all)
      add :added_by_user_id, references(:users, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create index(:record_files, [:team_id, :activity_id])

    alter table(:teams) do
      add :files_enabled, :boolean, null: false, default: false
    end
  end
end
