defmodule App.ViewData.EquipmentBatchTreeTest do
  use App.DataCase, async: true

  import App.DataFixtures
  import App.EquipmentBatchFixtures

  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentKind
  alias App.Repo
  alias App.ViewData.EquipmentBatchTree

  setup do
    context = batch_team_fixture()
    %{context: context, team: context.team, crew: context.crew}
  end

  describe "a truck at the hall" do
    setup %{context: context, team: team} do
      truck = truck_fixture(context)
      Map.put(truck, :tree, tree(team, truck.batch))
    end

    test "gives each draft its whole path and only its direct contents", context do
      %{tree: tree, truck: truck, l1: l1, radio_case: radio_case, batteries: batteries} = context

      assert EquipmentBatchTree.path_text(tree, {:draft, radio_case.id}) ==
               "Hall › Truck 2 › L1 · Front left › Radio case"

      titles = fn place -> tree |> EquipmentBatchTree.children(place) |> Enum.map(& &1.title) end
      assert titles.(:start) == ["Truck 2"]
      assert titles.({:draft, truck.id}) == ["L1 · Front left"]
      assert titles.({:draft, l1.id}) == ["Radio case", "AA batteries"]
      assert titles.({:draft, batteries.id}) == []
    end

    test "lists a review with what's inside each item right after it", %{tree: tree} do
      assert tree |> EquipmentBatchTree.walk() |> Enum.map(&{&1.level, &1.draft.title}) == [
               {0, "Truck 2"},
               {1, "L1 · Front left"},
               {2, "Radio case"},
               {3, "Radio 5"},
               {3, "Radio 6"},
               {3, "Radio 7"},
               {3, "Radio 8"},
               {2, "AA batteries"}
             ]
    end

    test "sends a parent before what's inside it", %{tree: tree} do
      order = tree |> EquipmentBatchTree.send_order() |> Enum.map(& &1.id)
      place = order |> Enum.with_index() |> Map.new()

      for draft <- tree.drafts, draft.parent_id != nil do
        assert place[draft.parent_id] < place[draft.id]
      end
    end

    test "has nothing to put right", %{tree: tree} do
      assert tree |> EquipmentBatchTree.problems() |> EquipmentBatchTree.clear?()
    end

    test "won't put an item inside itself, or in a count of supplies", context do
      %{tree: tree, radio_case: radio_case, radios: [radio | _rest], batteries: batteries} =
        context

      radio_case = EquipmentBatchTree.draft(tree, radio_case.id)

      assert {:error, "An item can't go inside itself."} =
               EquipmentBatchTree.takes(tree, {:draft, radio_case.id}, radio_case)

      assert {:error, "An item can't go inside itself."} =
               EquipmentBatchTree.takes(tree, {:draft, radio.id}, radio_case)

      assert {:error, "An item with a quantity above 1 can't hold others."} =
               EquipmentBatchTree.takes(tree, {:draft, batteries.id})

      assert {:error, "That place is gone. Choose another."} =
               EquipmentBatchTree.takes(tree, {:draft, 0})
    end

    test "offers each move with its path, and never where it is", context do
      %{tree: tree, radio_case: radio_case, truck: truck, l1: l1} = context
      radio_case = EquipmentBatchTree.draft(tree, radio_case.id)

      assert EquipmentBatchTree.move_places(tree, radio_case) == [
               {"Hall", :start},
               {"Hall › Truck 2", {:draft, truck.id}}
             ]

      assert {:draft, l1.id} == EquipmentBatchTree.parent(tree, {:draft, radio_case.id})
    end

    test "has no path for an item inside itself, and stops the send", context do
      %{team: team, batch: batch, l1: l1, radio_case: radio_case} = context

      l1 |> Ecto.Changeset.change(parent_id: radio_case.id) |> Repo.update!()

      tree = tree(team, batch)

      assert EquipmentBatchTree.path_text(tree, {:draft, l1.id}) == nil
      assert "Its place is gone. Move it." in EquipmentBatchTree.problems(tree).drafts[l1.id]

      assert %{path: nil} =
               tree |> EquipmentBatchTree.walk() |> Enum.find(&(&1.draft.id == l1.id))
    end

    test "asks for a category once D4H has lost the one chosen", context do
      %{team: team, batch: batch, truck: truck} = context
      before = team |> tree(batch) |> EquipmentBatchTree.fingerprint()

      team |> EquipmentKind.get_by_d4h_id(2) |> Repo.delete!()

      tree = tree(team, batch)

      assert EquipmentBatchTree.problems(tree).drafts == %{truck.id => ["Choose a category."]}
      assert EquipmentBatchTree.fingerprint(tree) != before
      assert Repo.get(EquipmentBatchItem, truck.id)
    end
  end

  describe "starting at an item the team has" do
    setup %{context: context, team: team} do
      yard = %{d4h_location_id: 70, location_title: "Hall"}

      truck =
        equipment_item_fixture(team, Map.merge(yard, %{title: "Truck 1", d4h_equipment_id: 501}))

      locker =
        equipment_item_fixture(team, %{
          title: "R1",
          d4h_equipment_id: 502,
          d4h_container_id: 501,
          location_title: nil
        })

      equipment_item_fixture(team, %{
        title: "Lost saw",
        d4h_equipment_id: 503,
        d4h_container_id: 501,
        status: "lost"
      })

      %{batch: batch_fixture(context, %{"start" => "item:501"}), truck: truck, locker: locker}
    end

    test "shows what's there already, and takes new items in it", context do
      %{team: team, crew: crew, batch: batch} = context
      draft = draft_fixture(team, crew, batch, {:item, 502}, "Pump")
      tree = tree(team, batch)

      assert EquipmentBatchTree.path_text(tree, :start) == "Hall › Truck 1"

      assert EquipmentBatchTree.path_text(tree, {:draft, draft.id}) ==
               "Hall › Truck 1 › R1 › Pump"

      assert [%{title: "R1"}] = EquipmentBatchTree.existing(tree, :start)
      assert [%{title: "Pump"}] = EquipmentBatchTree.children(tree, {:item, 502})
    end

    test "keeps a draft whose item is gone, with no place, and changes the fingerprint",
         context do
      %{team: team, crew: crew, batch: batch, locker: locker} = context
      draft = draft_fixture(team, crew, batch, {:item, 502}, "Pump")
      before = team |> tree(batch) |> EquipmentBatchTree.fingerprint()
      Repo.delete!(locker)
      tree = tree(team, batch)

      assert EquipmentBatchTree.path_text(tree, {:draft, draft.id}) == nil
      assert "Its place is gone. Move it." in EquipmentBatchTree.problems(tree).drafts[draft.id]
      assert EquipmentBatchTree.fingerprint(tree) != before
    end

    test "counts the items outside the start toward 10 deep", context do
      %{team: team, crew: crew, batch: batch} = context

      # Truck 1 and 9 more hold the last.
      deepest =
        Enum.reduce(1..10, :start, fn number, place ->
          {:draft, draft_fixture(team, crew, batch, place, "Box #{number}").id}
        end)

      assert {:error, "Items can only be 10 deep. Choose another place."} =
               team |> tree(batch) |> EquipmentBatchTree.takes(deepest)

      branch = draft_fixture(team, crew, batch, :start, "Branch")
      draft_fixture(team, crew, batch, {:draft, branch.id}, "Leaf")
      tree = tree(team, batch)
      {:draft, tenth} = deepest
      ninth = EquipmentBatchTree.parent(tree, deepest)

      assert EquipmentBatchTree.takes(tree, ninth) == :ok
      branch = EquipmentBatchTree.draft(tree, branch.id)

      assert {:error, "Items can only be 10 deep" <> _} =
               EquipmentBatchTree.takes(tree, ninth, branch)

      assert EquipmentBatchTree.draft(tree, tenth)
    end
  end

  test "an empty batch has nothing to send, and a new place comes first", context do
    batch = batch_fixture(context.context, %{"start" => "new", "new_place" => "Trailer bay"})
    tree = tree(context.team, batch)

    assert EquipmentBatchTree.problems(tree).batch == ["Add an item first."]
    assert EquipmentBatchTree.needed_setups(tree) == []

    draft_fixture(context.team, context.crew, batch, :start, %{
      "title" => "Trailer",
      "category" => "kind:2"
    })

    tree = tree(context.team, batch)
    assert EquipmentBatchTree.path_text(tree, :start) == "Trailer bay"
    assert [%{kind: :place, title: "Trailer bay"}] = EquipmentBatchTree.needed_setups(tree)
  end
end
