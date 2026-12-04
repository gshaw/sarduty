defmodule App.Repo.Migrations.AddBrandAndModelToEquipmentItems do
  use Ecto.Migration

  # D4H's brand and model titles on an item (#1142). Nil until the next refresh copies
  # them.
  def change do
    alter table(:equipment_items) do
      add :brand, :string
      add :model, :string
    end
  end
end
