defmodule App.Repo.Migrations.WriteSafetyReports do
  use Ecto.Migration

  # Members write safety reports, and team admins accept or decline them (#841 step 2).
  # A report's photos and PDFs wait in the file store, one row each here.
  def change do
    alter table(:safety_reports) do
      add :member_id, references(:members, on_delete: :nilify_all)
      add :decided_by_user_id, references(:users, on_delete: :nilify_all)
      add :decided_at, :utc_datetime_usec
      add :decline_reason, :text
      add :change_set_id, references(:change_sets, on_delete: :nilify_all)
      add :files_token, :string
    end

    create index(:safety_reports, [:member_id])

    create table(:safety_report_files) do
      add :safety_report_id, references(:safety_reports, on_delete: :delete_all), null: false
      add :file, :string, null: false
      add :file_name, :string, null: false
      add :content_type, :string, null: false
      add :file_size, :integer, null: false
      add :d4h_document_id, :integer
      timestamps(type: :utc_datetime_usec)
    end

    create index(:safety_report_files, [:safety_report_id])
  end
end
