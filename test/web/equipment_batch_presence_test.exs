defmodule Web.EquipmentBatchPresenceTest do
  use App.DataCase, async: false

  import App.EquipmentBatchFixtures

  alias Web.EquipmentBatchPresence

  defp elsewhere(fun) do
    test = self()

    pid =
      spawn_link(fn ->
        fun.()
        send(test, :entered)
        receive do: (:leave -> :ok)
      end)

    assert_receive :entered
    pid
  end

  test "names others in the branch, by direct child, and nobody once they leave" do
    context = %{team: team, crew: crew} = batch_team_fixture()
    truck = truck_fixture(context)
    tree = tree(team, truck.batch)
    priya = crew_fixture(team, "Priya Nair").user
    in_case = {:draft, truck.radio_case.id}
    working = &EquipmentBatchPresence.working(truck.batch, tree, crew.user, &1)

    EquipmentBatchPresence.enter(truck.batch, crew.user, "Cameron Ruiz", in_case)
    assert working.(:start) == %{}

    # 2 of their tabs are one name.
    pids =
      for _tab <- 1..2,
          do:
            elsewhere(fn ->
              EquipmentBatchPresence.enter(truck.batch, priya, "Priya Nair", in_case)
            end)

    assert working.(:start) == %{{:draft, truck.truck.id} => ["Priya Nair"]}
    assert working.({:draft, truck.l1.id}) == %{in_case => ["Priya Nair"]}
    assert working.(in_case) == %{}

    other = batch_fixture(context, %{"name" => "Other"})
    other_tree = tree(team, other)
    assert EquipmentBatchPresence.working(other, other_tree, crew.user, :start) == %{}

    for pid <- pids do
      monitor = Process.monitor(pid)
      send(pid, :leave)
      assert_receive {:DOWN, ^monitor, _, _, _}
    end

    assert_receive %Phoenix.Socket.Broadcast{event: "presence_diff", payload: %{leaves: left}}
                   when map_size(left) > 0

    assert_receive %Phoenix.Socket.Broadcast{event: "presence_diff", payload: %{leaves: left}}
                   when map_size(left) > 0

    assert working.(:start) == %{}
  end
end
