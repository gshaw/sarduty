defmodule App.Operation.SaveCheckLockTest do
  # Saving a check, Mark fixed, and Retire item wait on one lock on the item (#407 R46,
  # AS10). Each test holds one of them in its D4H stub and starts another.
  use App.DataCase

  import App.DataFixtures

  alias App.Accounts.User
  alias App.Model.Check
  alias App.Model.Checklist
  alias App.Model.EquipmentProblem
  alias App.Operation.MarkProblemFixed
  alias App.Operation.RetireEquipmentItem
  alias App.Operation.SaveCheck

  @tires "tires: pressure and tread"
  @lights "lights, signals, and horn"

  setup do
    %{team: team, member: member, user: user} = member_with_login_fixture(%{name: "Cameron Ruiz"})

    team =
      team
      |> Ecto.Changeset.change(checklists_enabled: true, d4h_access_key: "key")
      |> Repo.update!()

    truck = equipment_item_fixture(team, %{title: "Truck 1", d4h_equipment_id: 30})

    weekly =
      checklist_fixture(team, %{
        name: "Weekly truck check",
        items: [truck],
        lines: "Tires: pressure and tread\nLights, signals, and horn"
      })

    noor = member_fixture(team, %{name: "Noor Aziz"})

    check_fixture(truck, weekly, noor, %{
      answers: %{"Tires: pressure and tread" => {:problem, "Rear left tire low"}}
    })

    [tires] = EquipmentProblem.open_for_item(truck)
    %{team: team, member: member, user: user, truck: truck, weekly: weekly, tires: tires}
  end

  # D4H with Truck 1 at `status`. A write `hold` matches waits for `:go`; every write
  # sets the status it sends, and a retire sets Retired.
  defp stub_service(status, hold) do
    {:ok, state} = Agent.start_link(fn -> status end)
    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      path = String.replace(conn.request_path, ~r{^/v3/team/\d+}, "")
      reply(conn, conn.method, path, %{state: state, test: test, hold: hold})
    end)

    state
  end

  defp reply(conn, "GET", "/equipment/30", %{state: state}),
    do: Req.Test.json(conn, %{"id" => 30, "status" => Agent.get(state, & &1)})

  defp reply(conn, "GET", _path, _stub),
    do: Req.Test.json(conn, %{"results" => [], "totalSize" => 0, "page" => 0})

  defp reply(conn, method, path, stub) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    json = if body == "", do: %{}, else: Jason.decode!(body)
    if stub.hold.(method, path, json), do: wait(stub.test)
    sent = if String.ends_with?(path, "/retire"), do: "RETIRED", else: json["status"]
    Agent.update(stub.state, fn _old -> sent end)
    send(stub.test, {:sent, method, path, json})
    Req.Test.json(conn, %{"id" => 30})
  end

  defp wait(test) do
    send(test, {:held, self()})
    receive do: (:go -> :ok)
  end

  defp form(ctx, answers, shown) do
    %{
      checklist_id: ctx.weekly.id,
      opened_at: ctx.weekly.updated_at,
      shown: shown,
      answers: answers,
      readings: []
    }
  end

  defp answer(answer, note \\ nil, out? \\ false),
    do: %{answer: answer, note: note, out_of_service: out?}

  defp save_task(ctx, form),
    do:
      Task.async(fn -> SaveCheck.call(ctx.team, ctx.truck, ctx.member, ctx.user, form, now()) end)

  defp now, do: DateTime.utc_now()

  # The first task holds the lock in its stub; the second waits for it, then both finish.
  defp run_held(first, second) do
    assert_receive {:held, held}, 2000
    other = second.()
    refute Task.yield(other, 300)
    send(held, :go)
    {Task.await(first, 15_000), Task.await(other, 15_000)}
  end

  test "a check with its box waits on Mark fixed's return, then takes the item out", ctx do
    state = stub_service("UNSERVICEABLE", fn _m, _p, json -> json["status"] == "OPERATIONAL" end)
    user = %User{} = ctx.user

    fix =
      Task.async(fn ->
        MarkProblemFixed.call(ctx.team, ctx.tires.id, :return, [], user, now())
      end)

    form =
      form(
        ctx,
        %{@tires => answer(:ok), @lights => answer(:problem, "Left signal out", true)},
        %{}
      )

    assert {{:ok, :returned}, {:ok, %Check{} = check, %{status: nil}}} =
             run_held(fix, fn -> save_task(ctx, form) end)

    assert_received {:sent, "PATCH", "/equipment/30", %{"status" => "OPERATIONAL"}}
    assert_received {:sent, "PATCH", "/equipment/30", %{"status" => "UNSERVICEABLE"}}
    assert Agent.get(state, & &1) == "UNSERVICEABLE"
    assert check.change_set_row_id
    assert Repo.reload!(ctx.tires).closed_as == :fixed
  end

  test "a check from a page opened before, on the line marked fixed, saves nothing", ctx do
    stub_service("UNSERVICEABLE", fn _m, _p, json -> json["status"] == "OPERATIONAL" end)

    fix =
      Task.async(fn ->
        MarkProblemFixed.call(ctx.team, ctx.tires.id, :return, [], ctx.user, now())
      end)

    form =
      form(ctx, %{@tires => answer(:problem), @lights => answer(:ok)}, %{@tires => ctx.tires.id})

    assert {{:ok, :returned}, {:error, {:closed, [@tires]}}} =
             run_held(fix, fn -> save_task(ctx, form) end)

    assert length(Check.for_item(ctx.truck)) == 1
  end

  test "a check with its box waits on Retire item, then saves nothing and sends no status",
       ctx do
    stub_service("OPERATIONAL", fn _m, path, _json -> String.ends_with?(path, "/retire") end)

    retire =
      Task.async(fn ->
        RetireEquipmentItem.call(
          ctx.team,
          ctx.truck,
          %{"retired_on" => "2026-12-14"},
          ctx.user,
          now()
        )
      end)

    form =
      form(
        ctx,
        %{@tires => answer(:ok), @lights => answer(:problem, "Left signal out", true)},
        %{}
      )

    assert {{:ok, _item}, {:error, :not_covered}} =
             run_held(retire, fn -> save_task(ctx, form) end)

    refute_received {:sent, "PATCH", _path, _json}
    assert length(Check.for_item(ctx.truck)) == 1
    assert EquipmentProblem.open_for_item(ctx.truck) == []
    assert Repo.reload!(ctx.tires).closed_as == :retired
    assert Checklist.covers?(ctx.weekly, ctx.truck)
  end
end
