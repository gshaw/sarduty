defmodule App.Operation.RestoreTeamTest do
  @moduledoc """
  A delete and a restore against the real database file, since the 7-day copy reads it on
  its own connection, which can't see a sandbox's rows.
  """
  use ExUnit.Case, async: false

  import App.DataFixtures

  alias App.Adapter.FileStore
  alias App.Model.Event
  alias App.Model.Team
  alias App.Operation.DeleteTeam
  alias App.Operation.LoadImage
  alias App.Operation.RestoreTeam
  alias App.Repo
  alias Ecto.Adapters.SQL.Sandbox

  @tag :tmp_dir
  test "a restored team shows its logo", %{tmp_dir: dir} do
    config = Application.get_env(:sarduty, DeleteTeam, [])
    Application.put_env(:sarduty, DeleteTeam, Keyword.put(config, :snapshot_dir, dir))
    on_exit(fn -> Application.put_env(:sarduty, DeleteTeam, config) end)

    Sandbox.unboxed_run(Repo, fn ->
      team = team_fixture()

      try do
        team = team_logo_fixture(team, png_fixture(80, 40))
        {:ok, %{snapshot: copy}} = DeleteTeam.purge(team, reason: :admin, snapshot: true)
        refute Repo.get(Team, team.id)

        assert {:ok, %{"teams" => 1}} = RestoreTeam.call(copy, team.id)

        restored = Repo.get!(Team, team.id)
        assert restored.logo_at == team.logo_at
        assert {:ok, _png} = LoadImage.own_logo(restored, :square)
      after
        Repo.delete_all(Event)
        Repo.delete_all(Team)
        FileStore.delete_all(:teams, team.id)
      end
    end)
  end
end
