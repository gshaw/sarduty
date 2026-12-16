defmodule App.Operation.SendEquipmentBatchTest do
  use App.DataCase, async: false

  import App.EquipmentBatchFixtures

  alias App.Adapter.FileStore
  alias App.EquipmentStub
  alias App.Model.ChangeSet
  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentBatchPhoto
  alias App.Model.EquipmentBatchSetup
  alias App.Model.EquipmentItem
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.RunEquipmentBatch
  alias App.Operation.SaveEquipmentBatchCategories
  alias App.Operation.SaveEquipmentBatchItem
  alias App.ViewData.EquipmentBatchTree
  alias App.ViewModel.EquipmentBatchItemFormViewModel

  setup do
    batch_team_fixture()
  end

  defp now, do: DateTime.utc_now()
  defp reload(record), do: Repo.get!(record.__struct__, record.id)

  defp d4h_item(stub, title),
    do: stub |> EquipmentStub.list("/equipment") |> Enum.find(&(&1["ref"] == title))

  defp creates(stub),
    do: for({"POST", "/equipment", body} <- EquipmentStub.writes(stub), do: body)

  defp on(type, id), do: %{"resourceType" => type, "id" => id}

  describe "a whole truck" do
    test "goes outside in, each item in its own parent, with its new place and category",
         %{team: team, admin: admin} = context do
      truck = truck_fixture(context, %{"start" => "new", "new_place" => "Annex"})
      {:ok, setup} = add_category(context, truck.batch)

      draft = reload(truck.radio_case)
      choices = %{draft.id => {draft.version, %{"category" => "new:#{setup.id}"}}}

      {:ok, _saved} =
        SaveEquipmentBatchCategories.call(team, admin, truck.batch.id, choices, now())

      stub = EquipmentStub.start(team)
      assert {:ok, %EquipmentBatch{status: :sending}} = send_batch(context, truck.batch)
      assert %{status: :sent, send_error: nil} = reload(truck.batch)

      assert [
               {"POST", "/equipment-locations", %{"title" => "Annex"}},
               {"POST", "/equipment-categories", %{"title" => "Storage"}},
               {"POST", "/equipment-kinds", kind}
               | _items
             ] = EquipmentStub.writes(stub)

      [%{"id" => place}] = added(stub, "/equipment-locations", "Annex")
      [%{"id" => group}] = added(stub, "/equipment-categories", "Storage")
      [%{"id" => kind_id}] = added(stub, "/equipment-kinds", "Compartment")
      assert kind == %{"title" => "Compartment", "type" => "EQUIPMENT", "categoryId" => group}

      assert [_, _, _, _, _, _, _, _] = creates(stub)
      assert d4h_item(stub, "Truck 2")["location"] == on("EquipmentLocation", place)
      assert d4h_item(stub, "L1 · Front left")["location"] == inside(stub, "Truck 2")
      assert d4h_item(stub, "Radio case")["location"] == inside(stub, "L1 · Front left")
      assert d4h_item(stub, "AA batteries")["location"] == inside(stub, "L1 · Front left")
      assert d4h_item(stub, "Radio 8")["location"] == inside(stub, "Radio case")

      radio_case = stub |> creates() |> Enum.find(&(&1["ref"] == "Radio case"))
      assert %{"kindId" => ^kind_id, "categoryId" => ^group, "quantity" => 1} = radio_case

      refute stub
             |> creates()
             |> Enum.any?(&(Map.has_key?(&1, "status") or nil in Map.values(&1)))

      batteries = stub |> creates() |> Enum.find(&(&1["ref"] == "AA batteries"))
      assert %{"quantity" => 24, "dateExpires" => "2031-03-01" <> _} = batteries
      refute Map.has_key?(batteries, "barcode")

      # Every id is kept, every write is a set of its own, and the copy has the truck.
      for draft <- tree(team, truck.batch).drafts do
        assert %{outcome: :added, d4h_id: id, code_key: nil, change_set_row_id: row} = draft
        assert %ChangeSetRow{status: :applied, d4h_record_id: ^id} = Repo.get!(ChangeSetRow, row)

        assert %EquipmentItem{} =
                 Repo.get_by(EquipmentItem, team_id: team.id, d4h_equipment_id: id)
      end

      sets = Repo.all(ChangeSet)
      assert length(sets) == 11
      assert Enum.all?(sets, &(&1.source == :batches))
    end

    test "a second case keeps its own children", %{team: team, crew: crew} = context do
      truck = truck_fixture(context)
      l1 = {:draft, truck.l1.id}

      other =
        draft_fixture(team, crew, truck.batch, l1, %{"title" => "Case 2", "category" => "kind:1"})

      draft_fixture(team, crew, truck.batch, {:draft, other.id}, %{
        "title" => "Saw",
        "category" => "kind:1"
      })

      stub = EquipmentStub.start(team)

      send_batch(context, truck.batch)
      assert d4h_item(stub, "Saw")["location"] == inside(stub, "Case 2")
      assert d4h_item(stub, "Radio 5")["location"] == inside(stub, "Radio case")
      assert [_] = added(stub, "/equipment-brands", "Motorola")
    end

    test "goes into an item the team has", %{team: team, crew: crew} = context do
      App.DataFixtures.equipment_item_fixture(team, %{
        d4h_equipment_id: 400,
        title: "Trailer",
        d4h_location_id: 70,
        location_title: "Hall"
      })

      batch = batch_fixture(context, %{"start" => "item:400"})
      draft_fixture(team, crew, batch, :start, %{"title" => "Saw", "category" => "kind:1"})
      stub = EquipmentStub.start(team)

      assert {:ok, _batch} = send_batch(context, batch)
      assert d4h_item(stub, "Saw")["location"] == on("Equipment", 400)
    end
  end

  # Two batches for a new team can add the same place, and one is sent after the other.
  test "a new place another batch added since is used, not added again", context do
    batch = batch_fixture(context, %{"start" => "new", "new_place" => "Annex"})
    attrs = %{"title" => "Saw", "category" => "kind:1"}
    draft_fixture(context.team, context.crew, batch, :start, attrs)
    place_fixture(context.team, 71, "annex")
    stub = EquipmentStub.start(context.team)

    assert {:ok, _batch} = send_batch(context, batch)
    assert %{status: :sent, send_error: nil} = reload(batch)
    assert d4h_item(stub, "Saw")["location"] == on("EquipmentLocation", 71)
    assert [{"POST", "/equipment", _saw}] = EquipmentStub.writes(stub)
  end

  test "a group another batch added since is used, not the organization's or a second one",
       context do
    batch = batch_fixture(context)
    {:ok, setup} = add_category(context, batch)
    attrs = %{"title" => "Saw", "category" => "new:#{setup.id}"}
    draft_fixture(context.team, context.crew, batch, :start, attrs)

    stub = EquipmentStub.start(context.team)
    organization = %{"title" => "Storage", "owner" => %{"resourceType" => "Organisation"}}
    EquipmentStub.add(stub, "/equipment-categories", organization)
    group = EquipmentStub.add(stub, "/equipment-categories", %{"title" => "storage"})

    assert {:ok, _batch} = send_batch(context, batch)
    assert %{status: :sent, send_error: nil} = reload(batch)

    assert [{"POST", "/equipment-kinds", %{"categoryId" => ^group}}, {"POST", "/equipment", _}] =
             EquipmentStub.writes(stub)
  end

  defp inside(stub, title), do: on("Equipment", d4h_item(stub, title)["id"])

  defp added(stub, path, title),
    do: stub |> EquipmentStub.list(path) |> Enum.filter(&(&1["title"] == title))

  defp add_category(%{team: team, admin: admin}, batch) do
    params = %{
      "title" => "Compartment",
      "item_type" => "equipment",
      "group" => "add",
      "new_group" => "Storage"
    }

    SaveEquipmentBatchCategories.add(team, admin, batch.id, params, [], now())
  end

  describe "nothing is written when" do
    setup %{team: team} = context do
      truck = truck_fixture(context)
      %{truck: truck, stub: EquipmentStub.start(team)}
    end

    test "the batch changed since it was reviewed", %{truck: truck, stub: stub} = context do
      assert {:error, :batch_changed} = send_batch(context, truck.batch, version: 0)
      assert {:error, :batch_changed} = send_batch(context, truck.batch, fingerprint: 1)
      assert EquipmentStub.writes(stub) == []
      assert reload(truck.batch).status == :draft
    end

    test "a member, or someone viewing as one, asks", %{truck: truck, stub: stub} = context do
      assert {:error, :gone} = send_batch(%{context | admin: context.crew}, truck.batch)
      viewing = %{context.admin | viewing_as: context.crew.member}
      assert {:error, :viewing_as} = send_batch(%{context | admin: viewing}, truck.batch)
      assert EquipmentStub.writes(stub) == []
    end

    test "a code is on a new item in D4H", %{truck: truck, stub: stub} = context do
      EquipmentStub.add(stub, "/equipment", %{"ref" => "Axe", "barcode" => "cr-104"})
      assert {:ok, _batch} = send_batch(context, truck.batch)

      assert %{status: :draft, send_error: "The batch changed. Review it again."} =
               reload(truck.batch)

      assert EquipmentStub.writes(stub) == []

      [radio | _] = truck.radios
      problems = context.team |> tree(truck.batch) |> EquipmentBatchTree.problems()
      assert problems.drafts == %{radio.id => ["This barcode is already in use."]}
    end

    test "a category was renamed or the place deleted", %{truck: truck, stub: stub} = context do
      EquipmentStub.delete(stub, "/equipment-kinds", 1)

      EquipmentStub.add(stub, "/equipment-kinds", %{
        "id" => 1,
        "title" => "Old",
        "type" => "EQUIPMENT"
      })

      send_batch(context, truck.batch)
      assert reload(truck.batch).send_error == "The batch changed. Review it again."

      EquipmentStub.delete(stub, "/equipment-locations", 70)
      send_batch(context, truck.batch)
      assert %{status: :draft} = reload(truck.batch)
      assert EquipmentStub.writes(stub) == []
    end

    test "D4H can't be read whole", %{truck: truck, stub: stub} = context do
      for answer <- [500, :short, :dropped] do
        EquipmentStub.answer(stub, fn
          "GET", "/equipment", _body -> answer
          _method, _path, _body -> nil
        end)

        send_batch(context, truck.batch)
        assert %{status: :draft, send_error: error} = reload(truck.batch)
        assert error =~ "Nothing was sent."
      end

      assert EquipmentStub.writes(stub) == []
    end

    test "the group picked for a new category is gone", %{truck: truck, stub: stub} = context do
      %{team: team, admin: admin} = context
      group = %App.Adapter.D4H.EquipmentGroup{d4h_group_id: 9, title: "Storage"}
      params = %{"title" => "Case", "item_type" => "equipment", "group" => "d4h:9"}
      batch_id = truck.batch.id

      {:ok, setup} =
        SaveEquipmentBatchCategories.add(team, admin, batch_id, params, [group], now())

      choices = %{truck.l1.id => {reload(truck.l1).version, %{"category" => "new:#{setup.id}"}}}
      {:ok, _} = SaveEquipmentBatchCategories.call(team, admin, batch_id, choices, now())

      send_batch(context, truck.batch)
      assert %{status: :draft, send_error: error} = reload(truck.batch)
      assert error == "Case's group is gone from D4H. Choose another category for its items."
      assert EquipmentStub.writes(stub) == []
    end

    test "it's sent twice", %{truck: truck, stub: stub} = context do
      reviewed = tree(context.team, truck.batch)
      fingerprint = EquipmentBatchTree.fingerprint(reviewed)
      send_batch(context, truck.batch)
      assert length(creates(stub)) == 8

      for version <- [reviewed.batch.version, reload(truck.batch).version] do
        again = send_batch(context, truck.batch, version: version, fingerprint: fingerprint)
        assert again == {:error, :closed}
      end

      assert length(creates(stub)) == 8
    end
  end

  describe "a send that stops" do
    setup %{team: team} = context do
      truck = truck_fixture(context)
      %{truck: truck, stub: EquipmentStub.start(team)}
    end

    defp refuse(stub, title, answer) do
      EquipmentStub.answer(stub, fn
        "POST", "/equipment", %{"ref" => ^title} -> answer
        _method, _path, _body -> nil
      end)
    end

    test "at a refusal leaves the rest unsent, with no orphan", context do
      %{truck: truck, stub: stub} = context
      refuse(stub, "L1 · Front left", 409)
      send_batch(context, truck.batch)

      assert [%{"ref" => "Truck 2"}, %{"ref" => "L1 · Front left"}] = creates(stub)
      assert %{status: :needs_attention} = reload(truck.batch)
      assert %{outcome: :added} = reload(truck.truck)
      assert %{outcome: :refused, failure: "D4H refused it: No (409)"} = reload(truck.l1)
      assert %{outcome: :unsent} = reload(truck.radio_case)

      # The admin fixes it, and only the remainder goes, into the truck D4H has.
      refuse(stub, "nothing", nil)
      EquipmentStub.forget(stub)
      send_batch(context, truck.batch)
      assert length(creates(stub)) == 7
      assert d4h_item(stub, "L1 · Front left")["location"] == inside(stub, "Truck 2")
      assert reload(truck.batch).status == :sent
    end

    test "with no answer is unknown, and can't be sent again as it is", context do
      %{truck: truck, stub: stub} = context
      refuse(stub, "Radio case", :lost)
      send_batch(context, truck.batch)
      assert %{outcome: :unknown} = reload(truck.radio_case)
      refute stub |> creates() |> Enum.any?(&(&1["ref"] == "Radio 5"))

      EquipmentStub.forget(stub)
      assert {:error, :batch_changed} = send_batch(context, truck.batch)
      assert EquipmentStub.writes(stub) == []
    end

    test "with a 500 is unknown", %{truck: truck, stub: stub} = context do
      refuse(stub, "Truck 2", 500)
      send_batch(context, truck.batch)
      assert %{outcome: :unknown, failure: "D4H did not answer."} = reload(truck.truck)
    end

    test "deleting the last item left makes it sent", %{truck: truck, stub: stub} = context do
      %{team: team, admin: admin} = context
      refuse(stub, "AA batteries", 409)
      send_batch(context, truck.batch)

      for draft <- Enum.reverse(tree(team, truck.batch).drafts),
          EquipmentBatchItem.open?(draft),
          do: {:ok, _} = ChangeEquipmentBatch.delete(team, admin, truck.batch.id, draft.id, now())

      assert reload(truck.batch).status == :sent
    end

    test "an accepted parent that's gone since stops what goes in it", context do
      %{truck: truck, stub: stub, team: team} = context
      refuse(stub, "L1 · Front left", 409)
      send_batch(context, truck.batch)
      EquipmentStub.delete(stub, "/equipment", reload(truck.truck).d4h_id)
      refuse(stub, "nothing", nil)
      EquipmentStub.forget(stub)

      send_batch(context, truck.batch)
      assert EquipmentStub.writes(stub) == []
      problems = team |> tree(truck.batch) |> EquipmentBatchTree.problems()
      assert problems.drafts == %{truck.l1.id => ["Its place is gone. Move it."]}
    end
  end

  describe "a send whose process died" do
    setup context do
      truck = truck_fixture(context)
      batch = truck.batch |> Ecto.Changeset.change(status: :sending) |> Repo.update!()
      %{truck: %{truck | batch: batch}}
    end

    defp asked(context, step, status) do
      set =
        ChangeSet.propose!(%ChangeSet{team_id: context.team.id, source: :batches}, [
          %ChangeSetRow{action: :create_equipment_item, old_value: %{}, new_value: %{}}
        ])

      [row] = set.rows
      row |> Ecto.Changeset.change(status: status, d4h_record_id: 900) |> Repo.update!()

      step
      |> Ecto.Changeset.change(outcome: :sending, change_set_row_id: row.id)
      |> Repo.update!()
    end

    test "before any write is a draft again, and says so", %{truck: truck} do
      assert %{status: :draft, send_error: "The send stopped early." <> _} =
               RunEquipmentBatch.settle(truck.batch)
    end

    test "after D4H's answer was saved has the item", %{truck: truck} = context do
      asked(context, truck.truck, :applied)
      assert %{status: :needs_attention} = RunEquipmentBatch.settle(truck.batch)
      assert %{outcome: :added, d4h_id: 900} = reload(truck.truck)
    end

    test "before an answer is unknown", %{truck: truck} = context do
      asked(context, truck.truck, :proposed)
      assert %{status: :needs_attention} = RunEquipmentBatch.settle(truck.batch)
      assert %{outcome: :unknown, d4h_id: nil} = reload(truck.truck)
      assert %{status: :needs_attention, version: version} = reload(truck.batch)
      assert RunEquipmentBatch.settle(truck.batch).version == version
    end

    test "while one is running nothing is settled", %{truck: truck, team: team} do
      test = self()

      {:ok, :claimed} =
        RunEquipmentBatch.start(truck.batch, fn -> {:ok, :claimed} end, fn :claimed ->
          send(test, {:running, self()})
          receive do: (:go -> :ok)
        end)

      assert_receive {:running, pid}
      assert RunEquipmentBatch.settle(truck.batch).status == :sending
      assert RunEquipmentBatch.start(truck.batch, fn -> flunk() end, & &1) == {:error, :sending}
      assert tree(team, truck.batch).batch.status == :sending
      send(pid, :go)
      wait_for_send(truck.batch)
      assert reload(truck.batch).status == :draft
    end
  end

  describe "photos" do
    test "go after their items, the first as the picture, and leave the file store", context do
      %{team: team, crew: crew} = context
      batch = batch_fixture(context)
      photos = [prepared_photo(), prepared_photo(50, 40)]

      draft =
        draft_fixture(team, crew, batch, :start, %{"title" => "Radio 5", "category" => "kind:1"},
          photos: photos
        )

      Repo.update_all(EquipmentBatchPhoto, set: [state: :ready])
      stub = EquipmentStub.start(team)
      send_batch(context, batch)

      id = reload(draft).d4h_id

      assert [first, second] =
               for({"POST", "/documents", body} <- EquipmentStub.writes(stub), do: body)

      assert %{
               "title" => "Radio 5 · Photo 1",
               "profile" => "true",
               "restricted" => "UNRESTRICTED",
               "targetResourceType" => "Equipment"
             } = first

      assert first["targetResourceId"] == "#{id}"
      assert second["title"] == "Radio 5 · Photo 2"
      refute Map.has_key?(second, "profile")

      for photo <- Repo.all(EquipmentBatchPhoto) do
        assert %{outcome: :added, d4h_document_id: document} = photo
        assert is_integer(document)

        assert {:error, :not_found} =
                 photo |> EquipmentBatchPhoto.key(:tile) |> FileStore.get()
      end

      assert reload(batch).status == :sent
    end

    test "one that doesn't go leaves its item added and the rest going", context do
      %{team: team, crew: crew} = context
      batch = batch_fixture(context)

      for title <- ["Radio 5", "Radio 6"] do
        params = %{"title" => title, "category" => "kind:1"}
        draft_fixture(team, crew, batch, :start, params, photos: [prepared_photo()])
      end

      stub = EquipmentStub.start(team)

      EquipmentStub.answer(stub, fn
        "POST", "/documents", %{"title" => "Radio 5" <> _} -> 413
        _method, _path, _body -> nil
      end)

      send_batch(context, batch)
      assert [%{outcome: :refused}, %{outcome: :added}] = Repo.all(EquipmentBatchPhoto)
      assert reload(batch).status == :needs_attention
    end
  end

  test "the setups stay in their batch when a group is refused",
       %{team: team, admin: admin} = context do
    truck = truck_fixture(context)
    {:ok, setup} = add_category(context, truck.batch)
    choices = %{truck.l1.id => {reload(truck.l1).version, %{"category" => "new:#{setup.id}"}}}
    {:ok, _} = SaveEquipmentBatchCategories.call(team, admin, truck.batch.id, choices, now())
    stub = EquipmentStub.start(team)

    EquipmentStub.answer(stub, fn
      "POST", "/equipment-categories", _body -> 400
      _method, _path, _body -> nil
    end)

    send_batch(context, truck.batch)
    assert creates(stub) == []
    assert [%{outcome: :refused}] = EquipmentBatchSetup |> where(kind: :group) |> Repo.all()
    assert reload(truck.batch).status == :needs_attention

    draft = reload(truck.l1)

    assert {:ok, _draft} =
             SaveEquipmentBatchItem.change(
               team,
               admin,
               truck.batch.id,
               draft.id,
               draft.version,
               EquipmentBatchItemFormViewModel.from_draft(draft),
               %{"category" => "kind:1"},
               now()
             )
  end
end
