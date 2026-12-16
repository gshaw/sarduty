defmodule App.Operation.StartEquipmentBatchTest do
  use App.DataCase, async: true

  import App.DataFixtures
  import App.EquipmentBatchFixtures

  alias App.Adapter.D4H
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchMember
  alias App.Model.EquipmentBatchSetup
  alias App.Operation.StartEquipmentBatch
  alias App.Repo

  setup do
    Map.put(batch_team_fixture(), :now, DateTime.utc_now())
  end

  defp start(context, params, member_ids \\ [], who \\ nil),
    do:
      StartEquipmentBatch.call(
        context.team,
        who || context.admin,
        params,
        member_ids,
        context.now
      )

  test "starts at a place with nothing in it, an item, or a new place (DW1)", context do
    item = equipment_item_fixture(context.team, %{title: "Truck 1"})

    assert {:ok, %{start_kind: :place, start_d4h_id: 70, start_title: "Hall", status: :draft}} =
             start(context, %{"name" => "Truck 2", "start" => "place:70"})

    id = item.d4h_equipment_id

    assert {:ok, %{start_kind: :item, start_d4h_id: ^id}} =
             start(context, %{"name" => "Truck 1", "start" => "item:#{id}"})

    assert {:ok, %{start_kind: :new_place} = batch} =
             start(context, %{"name" => "Trailer", "start" => "new", "new_place" => "Trailer bay"})

    assert [%EquipmentBatchSetup{kind: :place, title: "Trailer bay"}] =
             Repo.preload(batch, :setups).setups
  end

  test "asks for a name and where it is, and adds no place twice", context do
    lost = equipment_item_fixture(context.team, %{status: "lost"})

    errors = fn params ->
      {:error, c} = start(context, params)
      errors_on(c)
    end

    assert errors.(%{}) == %{name: ["Enter a name."], start: ["Choose where it is."]}
    assert errors.(%{"name" => "A", "start" => "place:71"}) == %{start: ["Choose where it is."]}

    assert errors.(%{"name" => "A", "start" => "item:#{lost.d4h_equipment_id}"}) == %{
             start: ["Choose where it is."]
           }

    assert errors.(%{"name" => "A", "start" => "new"}) == %{new_place: ["Enter the new place."]}

    assert errors.(%{"name" => "A", "start" => "new", "new_place" => " hall "}) ==
             %{new_place: ["hall is a place already. Choose it from the list."]}

    assert Repo.aggregate(EquipmentBatch, :count) == 0
  end

  test "asks only members who can log in, and shows them the batch until it's sent (DW2)",
       context do
    %{team: team, crew: crew} = context
    priya = crew_fixture(team, "Priya Nair")
    stranger = member_fixture(team_fixture())

    {:ok, batch} =
      start(context, %{"name" => "Truck 2", "start" => "place:70"}, [
        crew.member.id,
        stranger.id,
        0
      ])

    assert [%{member_id: member_id}] = Repo.all(EquipmentBatchMember)
    assert member_id == crew.member.id
    assert [%{name: "Truck 2"}] = EquipmentBatch.asked(team, crew.member)
    assert EquipmentBatch.asked(team, priya.member) == []

    batch |> Ecto.Changeset.change(status: :sending) |> Repo.update!()
    assert EquipmentBatch.asked(team, crew.member) == []
  end

  test "only a team admin of a D4H team with batches on starts one", context do
    params = %{"name" => "Truck 2", "start" => "place:70"}
    assert start(context, params, [], context.crew) == {:error, :gone}
    assert start(context, params, [], %{context.crew | team_admin?: true}) == {:error, :gone}

    assert start(context, params, [], %{context.admin | viewing_as: context.crew.member}) ==
             {:error, :gone}

    set = fn fields ->
      context.team |> Repo.reload!() |> Ecto.Changeset.change(fields) |> Repo.update!()
    end

    set.(equipment_batches_enabled: false)
    assert start(context, params) == {:error, :gone}
    set.(equipment_batches_enabled: true, d4h_api_host: D4H.records_host())
    assert start(context, params) == {:error, :gone}
  end
end
