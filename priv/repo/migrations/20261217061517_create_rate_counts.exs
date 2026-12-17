defmodule App.Repo.Migrations.CreateRateCounts do
  use Ecto.Migration

  # Rate limit counts, shared by every server (#109). The window's end goes first in the
  # key, so the nightly prune reads one range of it and needs no index of its own.
  def change do
    create table(:rate_counts, primary_key: false) do
      add :expires_at, :utc_datetime, primary_key: true, null: false
      add :key, :string, primary_key: true, null: false
      add :count, :integer, null: false
    end
  end
end
