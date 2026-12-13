defmodule App.Repo.Migrations.AddCheckingToRecordFiles do
  use Ecto.Migration

  # The virus check (#1184 Part 2): a new file is checking until every stored variant is
  # clean. A file from before counts as clean.
  def up do
    alter table(:record_files) do
      add :checking, :boolean, default: false, null: false
    end
  end

  # Before Part 2 a file was a photo or a PDF, seen as soon as it was added. A file still
  # checking, or of any other type, goes; its stored files stay, as nothing names them.
  def down do
    execute """
    DELETE FROM record_files
    WHERE checking OR content_type NOT IN ('image/jpeg', 'application/pdf')
    """

    alter table(:record_files) do
      remove :checking
    end
  end
end
