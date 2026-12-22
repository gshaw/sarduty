defmodule App.Operation.RefreshD4HData.UpsertOffCallTimesTest do
  use App.DataCase

  import App.DataFixtures

  alias App.Adapter.D4H
  alias App.DutyStub
  alias App.Model.OffCallTime
  alias App.Operation.RefreshD4HData.UpsertOffCallTimes

  test "a slow read never writes over what a later one found" do
    team = team_fixture(%{d4h_access_key: "key"})
    member = member_fixture(team)
    now = DateTime.utc_now(:second)
    old = DutyStub.duty(1, member, now, DateTime.add(now, 1, :day))
    new = DutyStub.duty(2, member, now, DateTime.add(now, 2, :day))
    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)
      send(test, {:asked, self()})

      receive do
        {:answer, rows} -> DutyStub.answer(conn, rows)
      end
    end)

    d4h = D4H.build_context_from_team(team)
    slow = Task.async(fn -> UpsertOffCallTimes.call(d4h, team) end)
    assert_receive {:asked, slow_request}

    later = Task.async(fn -> UpsertOffCallTimes.call(d4h, team) end)
    # Without the lock the later read asks, and saves, before the slow one has its answer.
    refute_receive {:asked, _request}, 100

    send(slow_request, {:answer, [old]})
    assert {:ok, _team} = Task.await(slow)
    # The lock in tests, :global.trans, looks again after a wait that grows each time.
    assert_receive {:asked, later_request}, 4_000
    send(later_request, {:answer, [new]})
    assert {:ok, _team} = Task.await(later)

    assert [%{d4h_duty_id: 2}] = Repo.all(OffCallTime)
  end
end
