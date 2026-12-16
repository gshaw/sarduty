defmodule App.Repo.Migrations.AddContentsCheckFixes do
  use Ecto.Migration

  # Contents checks that fix things (#407, #1224). A check can find what's in a container
  # that D4H has somewhere else, Also here, keyed by that item, or something D4H doesn't
  # have at all, Not in D4H, with its name, an optional label, and an optional photo in
  # the file store under `photo_token`. Each is a problem on the container. A check keeps
  # the label it gave an item. Also here leaves the line index, since two items can share
  # a name, and gets one open problem per found item on a container.
  def change do
    alter table(:equipment_problems) do
      add :found_item_id, references(:equipment_items, on_delete: :delete_all)
      add :found_title, :string
      add :found_barcode, :string
      add :photo_token, :string
    end

    alter table(:check_answers) do
      add :label, :string
    end

    create index(:equipment_problems, [:found_item_id])

    drop unique_index(:equipment_problems, [:equipment_item_id, :line_key],
           where: "closed_at IS NULL AND missing_item_id IS NULL",
           name: :equipment_problems_open_line_index
         )

    create unique_index(:equipment_problems, [:equipment_item_id, :line_key],
             where: "closed_at IS NULL AND missing_item_id IS NULL AND found_item_id IS NULL",
             name: :equipment_problems_open_line_index
           )

    create unique_index(:equipment_problems, [:equipment_item_id, :found_item_id],
             where: "closed_at IS NULL AND found_item_id IS NOT NULL",
             name: :equipment_problems_open_found_index
           )
  end
end
