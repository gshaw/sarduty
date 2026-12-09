defmodule App.Repo.Migrations.AddActivityPhotosCheckedToTeams do
  use Ecto.Migration

  # Activity photos (#1032): whether a team admin checks each photo before the team
  # sees it. On to start, and a team admin turns it off on Features.
  def change do
    alter table(:teams) do
      add :activity_photos_checked, :boolean, null: false, default: true
    end
  end
end
