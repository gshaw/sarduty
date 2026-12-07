defmodule App.Repo.Migrations.AddDocumentsToSafetyReports do
  use Ecto.Migration

  def change do
    alter table(:safety_reports) do
      add :documents, {:array, :map}, null: false, default: []
    end
  end
end
