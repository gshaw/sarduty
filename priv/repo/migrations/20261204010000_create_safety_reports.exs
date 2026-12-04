defmodule App.Repo.Migrations.CreateSafetyReports do
  use Ecto.Migration

  # A copy of the team's D4H safety reports (#841 step 1), with its organization's
  # categories and severities. Read only for now: step 2 adds who wrote and accepted one.
  def change do
    create table(:safety_report_categories) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_category_id, :integer, null: false
      add :title, :string, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:safety_report_categories, [:team_id, :d4h_category_id])

    create table(:safety_report_severities) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_severity_id, :integer, null: false
      add :title, :string, null: false
      add :score, :integer
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:safety_report_severities, [:team_id, :d4h_severity_id])

    create table(:safety_reports) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :d4h_safety_report_id, :integer
      add :status, :string, null: false, default: "waiting"
      add :activity_id, references(:activities, on_delete: :nilify_all)
      add :d4h_category_id, :integer
      add :d4h_severity_id, :integer
      add :starts_at, :utc_datetime
      add :address, :string
      add :coordinate, :string
      add :description, :text
      add :cause, :text
      add :measures, :text
      add :custom_values, :map, null: false, default: %{}
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:safety_reports, [:team_id, :d4h_safety_report_id])
    create index(:safety_reports, [:activity_id])

    alter table(:teams) do
      add :safety_reports_enabled, :boolean, null: false, default: false
      add :d4h_safety_reports, :boolean, null: false, default: true
    end
  end
end
