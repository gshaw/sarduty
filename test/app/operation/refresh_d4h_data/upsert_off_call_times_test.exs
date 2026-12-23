defmodule App.Operation.RefreshD4HData.UpsertOffCallTimesTest do
  use App.DataCase

  import App.DataFixtures

  alias App.Adapter.D4H
  alias App.DutyStub
  alias App.Model.OffCallTime
  alias App.Operation.RefreshD4HData.UpsertOffCallTimes

  test "a slow read of the team never writes over what D4H has by now" do
    team = team_fixture(%{d4h_access_key: "key"})
    team = team |> Ecto.Changeset.change(on_call_enabled: true) |> Repo.update!()
    member = member_fixture(team)
    now = DateTime.utc_now(:second)
    old = DutyStub.duty(1, member, now, DateTime.add(now, 1, :day))
    tomorrow = DateTime.add(now, 2, :day)
    new = DutyStub.duty(2, member, now, tomorrow)

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)
      DutyStub.answer(conn, if(conn.query_params["member_id"], do: [new], else: [old]))
    end)

    assert {:ok, _team} = team |> D4H.build_context_from_team() |> UpsertOffCallTimes.call(team)
    assert [%{ends_at: ^tomorrow}] = Repo.all(OffCallTime)
  end
end
