defmodule App.Operation.RestoreTeamTest do
  # Not async: the snapshot's folder is the app's config.
  use App.DataCase
  use Oban.Testing, repo: App.Repo, engine: Oban.Engines.Lite

  import App.DataFixtures

  alias App.Model.Team
  alias App.Operation.DeleteTeam
  alias App.Worker.DeleteTeamFilesWorker

  # RestoreTeam.call/2 ATTACHes the copy, which SQLite refuses inside the sandbox's
  # transaction, so the team comes back here as its row.
  @tag :tmp_dir
  test "a team restored while its snapshot is kept keeps its photos and files", %{
    tmp_dir: dir
  } do
    team = team_fixture(%{photos_enabled: true})
    photo = activity_photo_fixture(activity_fixture(team), %{status: :accepted})
    config = Application.get_env(:sarduty, DeleteTeam, [])
    Application.put_env(:sarduty, DeleteTeam, snapshot_dir: dir)
    on_exit(fn -> Application.put_env(:sarduty, DeleteTeam, config) end)

    Oban.Testing.with_testing_mode(:manual, fn ->
      assert {:ok, %{snapshot: snapshot}} =
               DeleteTeam.purge(team, reason: :admin, snapshot: true)

      assert File.exists?(snapshot)

      assert_enqueued(
        worker: DeleteTeamFilesWorker,
        args: %{team_id: team.id},
        scheduled_at: {DateTime.add(DateTime.utc_now(), 7, :day), delta: 60}
      )
    end)

    assert photo |> activity_photo_files() |> Enum.all?(&match?({:ok, _bytes}, &1))

    team |> Ecto.put_meta(state: :built) |> Repo.insert!()

    assert {:cancel, _reason} = perform_job(DeleteTeamFilesWorker, %{team_id: team.id})
    assert photo |> activity_photo_files() |> Enum.all?(&match?({:ok, _bytes}, &1))
    assert Repo.get(Team, team.id)
  end
end
