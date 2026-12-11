defmodule App.Repo.Migrations.CreateD4HFileCopies do
  use Ecto.Migration

  # Copying from D4H (#1184 Part 4): each D4H document copied into Files, once. A row
  # outlives the file it made, so a file deleted or changed here is never copied again.
  # `record_files.d4h_document_id` marks a file that came from D4H, for its Added by.
  def change do
    create table(:d4h_file_copies) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_document_id, :integer, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:d4h_file_copies, [:team_id, :d4h_document_id])

    alter table(:record_files) do
      add :d4h_document_id, :integer
    end
  end
end
