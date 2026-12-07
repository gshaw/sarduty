defmodule App.Worker.DeleteTeamFilesWorkerTest do
  use App.DataCase, async: true
  use Oban.Testing, repo: App.Repo, engine: Oban.Engines.Lite

  import App.DataFixtures

  alias App.Adapter.FileStore
  alias App.Worker.DeleteTeamFilesWorker

  # A team deleted then restored before its files went keeps them: the restore left
  # out the rows that named the old ones, and it may have added new ones since.
  test "a team that is back keeps its files", %{} do
    team = team_fixture()
    key = FileStore.key(:teams, team.id, :activity_photo, "kept-token", "tile.jpg")
    :ok = FileStore.put(key, "bytes")

    assert {:cancel, _reason} = perform_job(DeleteTeamFilesWorker, %{team_id: team.id})
    assert FileStore.get(key) == {:ok, "bytes"}
  end

  test "a team that is gone loses every file under its prefix" do
    key = FileStore.key(:teams, 987_654, :activity_photo, "gone-token", "tile.jpg")
    :ok = FileStore.put(key, "bytes")

    assert :ok = perform_job(DeleteTeamFilesWorker, %{team_id: 987_654})
    assert FileStore.get(key) == {:error, :not_found}
  end
end
