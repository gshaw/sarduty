defmodule App.Repo.Migrations.AddFilledByToCustomFields do
  use Ecto.Migration

  def change do
    alter table(:custom_fields) do
      add :filled_by, :string
    end
  end
end
