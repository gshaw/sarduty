defmodule App.Repo.Migrations.AddContentsChecks do
  use Ecto.Migration

  # Contents checks (#407): a checklist can list what D4H says is inside each item it
  # covers, answered Here or Missing. A check keeps the item each such line listed, and a
  # Missing answer opens a problem on the container keyed by the missing item, not by the
  # line's words, so renaming it in D4H doesn't open a second one. A missing item D4H
  # deletes takes its problem with it, as an item takes its own.
  def change do
    alter table(:checklists) do
      add :contents, :boolean, null: false, default: false
    end

    alter table(:check_answers) do
      add :contents_item_id, references(:equipment_items, on_delete: :nilify_all)
    end

    alter table(:equipment_problems) do
      add :missing_item_id, references(:equipment_items, on_delete: :delete_all)
    end

    create index(:check_answers, [:contents_item_id])

    drop unique_index(:equipment_problems, [:equipment_item_id, :line_key],
           where: "closed_at IS NULL",
           name: :equipment_problems_open_line_index
         )

    create unique_index(:equipment_problems, [:equipment_item_id, :line_key],
             where: "closed_at IS NULL AND missing_item_id IS NULL",
             name: :equipment_problems_open_line_index
           )

    create unique_index(:equipment_problems, [:equipment_item_id, :missing_item_id],
             where: "closed_at IS NULL AND missing_item_id IS NOT NULL",
             name: :equipment_problems_open_missing_index
           )

    create index(:equipment_problems, [:missing_item_id])
  end
end
