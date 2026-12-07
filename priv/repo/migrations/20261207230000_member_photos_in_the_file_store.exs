defmodule App.Repo.Migrations.MemberPhotosInTheFileStore do
  use Ecto.Migration

  # A waiting photo's files go in the file store, under the row's token (docs/files.md),
  # so member_photo_files and its bytes go. No team has Member photos yet, so nothing
  # waits in production; a dev database's waiting photos go with their bytes.
  def up do
    execute "DELETE FROM member_photos WHERE status = 'waiting'"
    drop table(:member_photo_files)

    alter table(:member_photos) do
      add :files_token, :string
    end
  end

  def down do
    alter table(:member_photos) do
      remove :files_token
    end

    create table(:member_photo_files) do
      add :member_photo_id, references(:member_photos, on_delete: :delete_all), null: false
      add :bytes, :binary, null: false
      add :cleaned_bytes, :binary
    end

    create unique_index(:member_photo_files, [:member_photo_id])
  end
end
