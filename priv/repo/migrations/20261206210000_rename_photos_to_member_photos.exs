defmodule App.Repo.Migrations.RenamePhotosToMemberPhotos do
  use Ecto.Migration

  # Photos is two switches: Member photos, this one, and Activity photos, which has its
  # own (#1028, #1032).
  def change do
    rename table(:teams), :photos_enabled, to: :member_photos_enabled
  end
end
