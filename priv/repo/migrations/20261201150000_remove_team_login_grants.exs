defmodule App.Repo.Migrations.RemoveTeamLoginGrants do
  use Ecto.Migration

  # Grant events go first: their kinds left Event's enum and would fail to load (#1132).
  # Down restores the table empty, as 20261004020000 and 20261025010000 left it.
  def up do
    execute "DELETE FROM events WHERE kind IN ('login_grant_added', 'login_grant_removed')"
    drop table(:team_login_grants)
  end

  def down do
    create table(:team_login_grants) do
      add :team_id, references(:teams, on_delete: :delete_all), null: false
      add :email, :string, null: false
      add :reason, :string
      add :added_by_user_id, references(:users, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:team_login_grants, [:team_id, :email])
  end
end
