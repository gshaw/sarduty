defmodule App.Repo.Migrations.AddToolCallsToAiAsks do
  use Ecto.Migration

  def change do
    alter table(:ai_asks) do
      add :tool_calls, :map
    end
  end
end
