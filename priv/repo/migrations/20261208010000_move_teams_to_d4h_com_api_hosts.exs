defmodule App.Repo.Migrations.MoveTeamsToD4HComAPIHosts do
  use Ecto.Migration

  # D4H deprecated its api.*.d4h.org hosts for the api.team-manager.*.d4h.com ones it
  # documents. Staging (api.st.d4h.org) has no documented d4h.com host, so it stays.
  @hosts [
    {"api.d4h.org", "api.team-manager.us.d4h.com"},
    {"api.ca.d4h.org", "api.team-manager.ca.d4h.com"},
    {"api.eu.d4h.org", "api.team-manager.eu.d4h.com"},
    {"api.ap.d4h.org", "api.team-manager.ap.d4h.com"}
  ]

  def up do
    for {old, new} <- @hosts do
      execute("UPDATE teams SET d4h_api_host = '#{new}' WHERE d4h_api_host = '#{old}'")
    end
  end

  def down do
    for {old, new} <- @hosts do
      execute("UPDATE teams SET d4h_api_host = '#{old}' WHERE d4h_api_host = '#{new}'")
    end
  end
end
