defmodule App.Repo.Migrations.AddActivityPhotosEnabledToTeams do
  use Ecto.Migration

  # Activity photos (#1032): a team admin's switch on Features, apart from Member photos.
  def change do
    alter table(:teams) do
      add :activity_photos_enabled, :boolean, null: false, default: false
    end
  end
end
