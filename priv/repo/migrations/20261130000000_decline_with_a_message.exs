defmodule App.Repo.Migrations.DeclineWithAMessage do
  use Ecto.Migration

  # A team admin declines a photo with a message alone, no reason from a list, and the
  # decline asks the member for another by email (#1028): the ask a decline made is
  # `declined`, so its email says the photo was declined.
  def change do
    alter table(:photo_asks) do
      add :declined, :boolean, null: false, default: false
    end

    alter table(:member_photos) do
      remove :decline_reason, :string
    end
  end
end
