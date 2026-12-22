defmodule App.Repo.Migrations.AddMembershipLettersToTeams do
  use Ecto.Migration

  def change do
    alter table(:teams) do
      add :membership_letters_enabled, :boolean, default: false, null: false
    end
  end
end
