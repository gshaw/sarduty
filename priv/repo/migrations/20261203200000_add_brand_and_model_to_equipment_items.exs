defmodule App.Repo.Migrations.AddBrandAndModelToEquipmentItems do
  use Ecto.Migration

  # Nil until the next refresh copies them (#1142).
  def change do
    alter table(:equipment_items) do
      add :brand, :string
      add :model, :string
    end
  end
end
