defmodule App.Worker.RefreshTeamDataWorkerTest do
  use App.DataCase
  use Oban.Testing, repo: App.Repo

  import App.DataFixtures

  alias App.Model.Event
  alias App.Operation.CheckRefreshMisses
  alias App.Worker.RefreshTeamDataWorker
  alias App.Worker.SyncTeamChangesWorker

  test "a team has one refresh waiting or running at a time" do
    team = team_fixture()
    other = team_fixture()

    Oban.Testing.with_testing_mode(:manual, fn ->
      {:ok, first} = RefreshTeamDataWorker.enqueue(team)
      {:ok, second} = RefreshTeamDataWorker.enqueue(team)
      {:ok, third} = RefreshTeamDataWorker.enqueue(other)

      refute first.conflict?
      assert second.conflict?
      refute third.conflict?
    end)
  end

  test "a refresh waits for its team's running sync, so the sync's rows don't count as missed" do
    team = team_fixture(%{d4h_access_key: "test-key"})
    other = team_fixture()
    test_pid = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      send(test_pid, :d4h_called)
      conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{})
    end)

    executing_sync(other)
    refute perform_job(RefreshTeamDataWorker, %{team_id: team.id}) == {:snooze, 5}
    assert d4h_calls() > 0
    assert refreshes(team) == 1

    executing_sync(team)
    assert perform_job(RefreshTeamDataWorker, %{team_id: team.id}) == {:snooze, 5}
    assert d4h_calls() == 0
    assert refreshes(team) == 1
  end

  test "a night's missed rows are weighed against the team's last 30 nights" do
    team = team_fixture()
    other = team_fixture()
    now = ~U[2026-12-13 06:30:00.000000Z]

    for day <- 1..8 do
      record(team, now, day, %{outcome: "ok", missed: %{attendance: 2}})
      record(other, now, day, %{outcome: "ok", missed: %{attendance: 50}})
    end

    record(team, now, 9, %{outcome: "failed", error: "D4H didn't answer"})
    record(team, now, 40, %{outcome: "ok", missed: %{attendance: 90}})

    assert CheckRefreshMisses.call(team.id, %{attendance: 2}, now) == []

    assert CheckRefreshMisses.call(team.id, %{attendance: 20}, now) ==
             [%{table: "attendance", count: 20, normal: 2}]
  end

  defp d4h_calls(count \\ 0) do
    receive do
      :d4h_called -> d4h_calls(count + 1)
    after
      0 -> count
    end
  end

  defp executing_sync(team) do
    %{team_id: team.id}
    |> SyncTeamChangesWorker.new()
    |> Ecto.Changeset.put_change(:state, "executing")
    |> Repo.insert!()
  end

  defp refreshes(team) do
    Event
    |> where([e], e.team_id == ^team.id and e.kind == :d4h_team_refresh)
    |> Repo.aggregate(:count)
  end

  defp record(team, now, days_ago, data) do
    Event.record!(:d4h_team_refresh,
      team_id: team.id,
      data: data,
      occurred_at: DateTime.add(now, -days_ago, :day)
    )
  end
end
