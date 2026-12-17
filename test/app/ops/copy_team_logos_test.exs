defmodule App.Ops.CopyTeamLogosTest do
  # Not async: some tests change the app's config.
  use App.DataCase, async: false

  import App.DataFixtures

  alias App.Adapter.FileStore
  alias App.FileStoreOff
  alias App.Model.Team
  alias App.Ops.CopyTeamLogos

  @saved_at ~U[2026-11-13 10:00:00.000000Z]

  defp outcomes do
    {:ok, %{rows: rows}} = CopyTeamLogos.run([])
    Map.new(rows, fn [id, _subdomain, outcome] -> {id, outcome} end)
  end

  defp stored(team), do: team |> Team.logo_key() |> FileStore.get()

  test "copies each logo, lists every team, and changes nothing the second time" do
    undated = team_fixture()
    volume_logo_fixture(undated, "undated")
    dated = Team.put_logo_at!(team_fixture(), @saved_at)
    volume_logo_fixture(dated, "dated")
    newer = team_logo_fixture(team_fixture(), "newer")
    volume_logo_fixture(newer, "old")
    in_store = team_logo_fixture(team_fixture(), "logo")
    missing = Team.put_logo_at!(team_fixture(), @saved_at)
    none = team_fixture()

    assert outcomes() == %{
             undated.id => "copied",
             dated.id => "copied",
             newer.id => "kept the store's, saved since",
             in_store.id => "in the store, none on the volume",
             missing.id => "MISSING: has logo_at, but no file anywhere",
             none.id => "no logo"
           }

    assert stored(undated) == {:ok, "undated"}
    assert stored(dated) == {:ok, "dated"}
    assert stored(newer) == {:ok, "newer"}
    assert %{logo_at: %DateTime{} = logo_at} = Repo.reload!(undated)
    assert Repo.reload!(dated).logo_at == @saved_at
    assert Repo.reload!(newer).logo_at == newer.logo_at

    again = outcomes()
    assert again[undated.id] == "already in the store"
    assert again[dated.id] == "already in the store"
    assert again[newer.id] == "kept the store's, saved since"
    assert Repo.reload!(undated).logo_at == logo_at
  end

  test "a store that refuses a logo leaves the team as it was, and says so" do
    team = team_fixture()
    volume_logo_fixture(team)
    FileStoreOff.use_s3()
    Req.Test.stub(FileStore, &Plug.Conn.send_resp(&1, 403, ""))

    assert outcomes() == %{team.id => "FAILED: S3 answered 403"}
    assert Repo.reload!(team).logo_at == nil
  end

  test "a copy that reads back different isn't called copied" do
    team = team_fixture()
    volume_logo_fixture(team, "logo")
    FileStoreOff.use_s3()
    {:ok, put?} = Agent.start_link(fn -> false end)

    Req.Test.stub(FileStore, fn conn ->
      case {conn.method, Agent.get(put?, & &1)} do
        {"PUT", _put?} ->
          Agent.update(put?, fn _ -> true end)
          Plug.Conn.send_resp(conn, 200, "")

        {"GET", false} ->
          Plug.Conn.send_resp(conn, 404, "")

        {"GET", true} ->
          Plug.Conn.send_resp(conn, 200, "lo")
      end
    end)

    assert outcomes() == %{team.id => "FAILED: read back different bytes"}
    assert Repo.reload!(team).logo_at == nil
  end

  test "bin/prod lists it" do
    {:ok, lines} = App.Ops.run(%{"task" => "list"})
    assert Enum.any?(lines, &String.starts_with?(&1, "fix copy-team-logos"))
  end

  test "a server with no file store refuses" do
    FileStoreOff.turn_off()
    assert CopyTeamLogos.run([]) == {:error, "This server has no file store."}
  end
end
