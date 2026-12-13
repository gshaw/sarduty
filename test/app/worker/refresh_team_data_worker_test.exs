defmodule App.Worker.RefreshTeamDataWorkerTest do
  use App.DataCase

  import App.DataFixtures

  alias App.Model.Event
  alias App.Operation.CheckRefreshMisses
  alias App.Worker.RefreshTeamDataWorker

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

  # The normal comes from the team's own ok refreshes in the last 30 days, as their
  # events read back (#1182, R3).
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

  defp record(team, now, days_ago, data) do
    Event.record!(:d4h_team_refresh,
      team_id: team.id,
      data: data,
      occurred_at: DateTime.add(now, -days_ago, :day)
    )
  end
end
