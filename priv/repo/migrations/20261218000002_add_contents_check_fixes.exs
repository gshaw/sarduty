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
      add :found_title, :text
      add :found_barcode, :text
      add :photo_token, :text
    end

    alter table(:check_answers) do
      add :label, :text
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

    # Delete team and Restore team fill tables in any order, as the baseline says.
    execute(
      """
      DO $$
      DECLARE fk record;
      BEGIN
        FOR fk IN
          SELECT conrelid::regclass AS tbl, conname FROM pg_constraint
          WHERE contype = 'f' AND NOT condeferrable
            AND conrelid::regclass::text = 'equipment_problems'
        LOOP
          EXECUTE format('ALTER TABLE %s ALTER CONSTRAINT %I DEFERRABLE INITIALLY IMMEDIATE', fk.tbl, fk.conname);
        END LOOP;
      END $$
      """,
      ""
    )
  end
end
