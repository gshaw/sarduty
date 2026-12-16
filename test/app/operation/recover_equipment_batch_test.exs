defmodule App.Operation.RecoverEquipmentBatchTest do
  use App.DataCase, async: false

  import App.EquipmentBatchFixtures

  alias App.EquipmentStub
  alias App.Model.EquipmentBatchSetup
  alias App.Operation.RecoverEquipmentBatch

  setup do
    context = batch_team_fixture()
    truck = truck_fixture(context)
    Map.merge(context, %{truck: truck, stub: EquipmentStub.start(context.team)})
  end

  defp lose(stub, title, answer) do
    EquipmentStub.answer(stub, fn
      "POST", "/equipment", %{"ref" => ^title} -> answer
      _method, _path, _body -> nil
    end)
  end

  defp now, do: DateTime.utc_now()
  defp reload(record), do: Repo.get!(record.__struct__, record.id)

  defp creates(stub),
    do: for({"POST", "/equipment", body} <- EquipmentStub.writes(stub), do: body["ref"])

  defp find(%{team: team, truck: truck}, who, step),
    do: RecoverEquipmentBatch.find(team, who, truck.batch.id, step, now())

  defp match(%{team: team, truck: truck}, who, step, id),
    do: RecoverEquipmentBatch.match(team, who, truck.batch.id, step, id, now())

  defp missing(%{team: team, truck: truck}, who, step),
    do: RecoverEquipmentBatch.missing(team, who, truck.batch.id, step, now())

  test "an item D4H has is found under its parent, matched, and never sent again", context do
    %{truck: truck, stub: stub, admin: admin} = context
    lose(stub, "Radio case", :lost)
    send_batch(context, truck.batch)
    step = {:item, truck.radio_case.id}

    assert {:ok, [%{d4h_id: id, title: "Radio case", detail: detail}]} =
             find(context, admin, step)

    assert detail == "Hall › Truck 2 › L1 · Front left"
    assert {:error, "D4H has Radio case now. Select the match."} = missing(context, admin, step)
    assert {:error, "D4H doesn't have that now. Look again."} = match(context, admin, step, 1)
    assert {:ok, %{outcome: :added, d4h_id: ^id}} = match(context, admin, step, id)

    EquipmentStub.forget(stub)
    lose(stub, "nothing", nil)
    send_batch(context, truck.batch)
    assert creates(stub) == ["AA batteries", "Radio 5", "Radio 6", "Radio 7", "Radio 8"]
    assert reload(truck.batch).status == :sent

    radio = stub |> EquipmentStub.list("/equipment") |> Enum.find(&(&1["ref"] == "Radio 5"))
    assert radio["location"]["id"] == id
  end

  test "an item D4H doesn't have is missing, and goes with what's left", context do
    %{truck: truck, stub: stub, admin: admin} = context
    lose(stub, "Radio case", 503)
    send_batch(context, truck.batch)
    step = {:item, truck.radio_case.id}

    assert {:ok, []} = find(context, admin, step)
    assert {:ok, %{outcome: :unsent}} = missing(context, admin, step)
    assert {:error, "This is settled already."} = missing(context, admin, step)

    EquipmentStub.forget(stub)
    lose(stub, "nothing", nil)
    send_batch(context, truck.batch)
    assert "Radio case" in creates(stub)
    refute "Truck 2" in creates(stub)
    assert reload(truck.batch).status == :sent
  end

  test "an item of the same name somewhere else, or from before, isn't a match", context do
    %{truck: truck, stub: stub, admin: admin} = context
    old = %{"resourceType" => "EquipmentLocation", "id" => 70}
    EquipmentStub.add(stub, "/equipment", %{"ref" => "Truck 2", "location" => old})
    lose(stub, "Truck 2", :dropped)
    send_batch(context, truck.batch)
    EquipmentStub.add(stub, "/equipment", %{"ref" => "Truck 2"})
    step = {:item, truck.truck.id}
    assert {:ok, []} = find(context, admin, step)

    EquipmentStub.add(stub, "/equipment", %{"ref" => "Engine", "barcode" => " cr-101"})
    assert {:ok, [%{title: "Engine"}]} = find(context, admin, step)
  end

  test "nothing is settled when D4H can't be read, or by a member", context do
    %{truck: truck, stub: stub, admin: admin, crew: crew} = context
    lose(stub, "Truck 2", :lost)
    send_batch(context, truck.batch)
    step = {:item, truck.truck.id}
    assert {:error, :gone} = find(context, crew, step)

    EquipmentStub.answer(stub, fn
      "GET", "/equipment", _body -> :short
      _method, _path, _body -> nil
    end)

    assert {:error, "D4H did not answer. Try again."} = missing(context, admin, step)
    assert reload(truck.truck).outcome == :unknown
  end

  test "a place, a group, and a category are found by name", context do
    %{team: team, truck: truck, stub: stub, admin: admin} = context

    EquipmentStub.add(stub, "/equipment-locations", %{"id" => 71, "title" => "Annex"})
    EquipmentStub.add(stub, "/equipment-categories", %{"id" => 72, "title" => "storage "})
    EquipmentStub.add(stub, "/equipment-kinds", %{"id" => 73, "title" => "Case"})

    org = %{"title" => "Storage", "owner" => %{"resourceType" => "Organisation"}}
    EquipmentStub.add(stub, "/equipment-categories", org)
    truck.batch |> Ecto.Changeset.change(status: :needs_attention) |> Repo.update!()

    for {kind, title, id} <- [
          {:place, "Annex", 71},
          {:group, "Storage", 72},
          {:category, "Case", 73}
        ] do
      setup =
        Repo.insert!(%EquipmentBatchSetup{
          team_id: team.id,
          equipment_batch_id: truck.batch.id,
          kind: kind,
          title: title,
          title_key: EquipmentBatchSetup.title_key(title),
          outcome: :unknown
        })

      assert {:ok, [%{d4h_id: ^id}]} = find(context, admin, {:setup, setup.id})

      assert {:ok, %{d4h_id: ^id, outcome: :added}} =
               match(context, admin, {:setup, setup.id}, id)
    end
  end
end
