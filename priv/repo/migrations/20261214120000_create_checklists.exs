defmodule App.Repo.Migrations.CreateChecklists do
  use Ecto.Migration

  # Checklists (#407): a team admin's checklist covers items by category, model, or name,
  # and a member's check of one item keeps an answer per line and a problem per fault, the
  # way D4H keeps an inspection, so a later send to D4H is a mapping. Checks and problems
  # go with their item; a deleted checklist leaves its checks, which keep its name.
  def change do
    alter table(:teams) do
      add :checklists_enabled, :boolean, null: false, default: false
    end

    create table(:checklists) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :lines, {:array, :map}, null: false
      add :readings, {:array, :string}, null: false
      add :covers, :string, null: false
      add :d4h_kind_id, :integer
      add :d4h_model_id, :integer
      add :how_often, :string, null: false
      add :how_often_set_at, :utc_datetime_usec, null: false
      add :everyone, :boolean, null: false, default: false
      add :group_id, references(:groups, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create index(:checklists, [:team_id])
    create index(:checklists, [:group_id])

    create table(:checklist_items) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :checklist_id, references(:checklists, on_delete: :delete_all), null: false

      add :equipment_item_id, references(:equipment_items, on_delete: :delete_all), null: false
    end

    create unique_index(:checklist_items, [:checklist_id, :equipment_item_id])
    create index(:checklist_items, [:equipment_item_id])
    create index(:checklist_items, [:team_id])

    create table(:checks) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false

      add :equipment_item_id, references(:equipment_items, on_delete: :delete_all), null: false

      add :checklist_id, references(:checklists, on_delete: :nilify_all)
      add :member_id, references(:members, on_delete: :nilify_all)
      add :checklist_name, :string, null: false
      add :readings, {:array, :map}, null: false
      add :change_set_row_id, references(:change_set_rows, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create index(:checks, [:equipment_item_id, :inserted_at])
    create index(:checks, [:checklist_id])
    create index(:checks, [:member_id])
    create index(:checks, [:team_id])
    create index(:checks, [:change_set_row_id])

    create table(:equipment_problems) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false

      add :equipment_item_id, references(:equipment_items, on_delete: :delete_all), null: false

      add :check_id, references(:checks, on_delete: :delete_all), null: false
      add :line_text, :string, null: false
      add :line_key, :string, null: false
      add :note, :text, null: false
      add :closed_at, :utc_datetime_usec
      add :closed_as, :string
      add :closed_by_user_id, references(:users, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    # One open problem a line on an item, even from two phones at once.
    create unique_index(:equipment_problems, [:equipment_item_id, :line_key],
             where: "closed_at IS NULL",
             name: :equipment_problems_open_line_index
           )

    create index(:equipment_problems, [:check_id])
    create index(:equipment_problems, [:team_id])
    create index(:equipment_problems, [:closed_by_user_id])

    create table(:check_answers) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :check_id, references(:checks, on_delete: :delete_all), null: false
      add :position, :integer, null: false
      add :heading, :boolean, null: false, default: false
      add :text, :string, null: false
      add :answer, :string
      add :note, :text
      add :out_of_service, :boolean, null: false, default: false
      add :equipment_problem_id, references(:equipment_problems, on_delete: :nilify_all)
    end

    create index(:check_answers, [:check_id, :position])
    create index(:check_answers, [:equipment_problem_id])
    create index(:check_answers, [:team_id])
  end
end
