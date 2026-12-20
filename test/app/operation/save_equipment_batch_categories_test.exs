defmodule App.Operation.SaveEquipmentBatchCategoriesTest do
  use App.DataCase, async: true

  import App.EquipmentBatchFixtures

  alias App.Model.EquipmentBatchSetup
  alias App.Operation.SaveEquipmentBatchCategories
  alias App.Repo
  alias App.ViewData.EquipmentBatchTree

  @groups [
    %{d4h_group_id: 9, title: "Storage", organization_owned: false},
    %{d4h_group_id: 10, title: "Provincial", organization_owned: true}
  ]

  setup do
    context = batch_team_fixture()
    batch = batch_fixture(context)
    Map.merge(context, %{batch: batch, now: DateTime.utc_now()})
  end

  defp save(context, choices, who \\ nil),
    do:
      SaveEquipmentBatchCategories.call(
        context.team,
        who || context.admin,
        context.batch.id,
        choices,
        context.now
      )

  defp add(context, params, groups \\ @groups),
    do:
      SaveEquipmentBatchCategories.add(
        context.team,
        context.admin,
        context.batch.id,
        params,
        groups,
        context.now
      )

  defp errors({:error, changeset}), do: errors_on(changeset)

  test "saves the rows reviewed, and leaves one scanned since as it is (DW10)", context do
    %{team: team, crew: crew, batch: batch} = context

    [a, b] =
      for title <- ["Radio 5", "Radio 6"], do: draft_fixture(team, crew, batch, :start, title)

    scanned = draft_fixture(team, crew, batch, :start, "Radio 7")

    assert save(context, %{
             a.id => {1, %{"category" => "kind:1"}},
             b.id => {1, %{"category" => "kind:2"}}
           }) == {:ok, 2}

    tree = tree(team, batch)

    title = fn draft ->
      EquipmentBatchTree.category(tree, EquipmentBatchTree.draft(tree, draft.id))
    end

    assert title.(a).title == "Radio"
    assert title.(b).title == "Truck"
    assert title.(scanned) == nil
  end

  test "refuses a row someone changed or deleted since, and saves none", context do
    %{team: team, crew: crew, batch: batch} = context

    [a, b] =
      for title <- ["Radio 5", "Radio 6"], do: draft_fixture(team, crew, batch, :start, title)

    {:ok, 1} = save(context, %{a.id => {1, %{"category" => "kind:1"}}})

    assert save(context, %{
             a.id => {1, %{"category" => "kind:2"}},
             b.id => {1, %{"category" => "kind:2"}}
           }) ==
             {:error, :batch_changed}

    assert save(context, %{
             b.id => {1, %{"category" => "kind:2"}},
             0 => {1, %{"category" => "kind:2"}}
           }) == {:error, :batch_changed}

    assert Repo.reload!(b).d4h_kind_id == nil
    assert save(context, %{b.id => {1, %{"category" => "kind:2"}}}, crew) == {:error, :gone}
  end

  test "adds a group once and puts categories in it (DW10)", context do
    assert {:ok, compartment} =
             add(context, %{"title" => "Compartment", "group" => "add", "new_group" => "Vehicles"})

    group = Repo.get!(EquipmentBatchSetup, compartment.group_id)
    assert {group.kind, group.title} == {:group, "Vehicles"}
    assert {:ok, case_category} = add(context, %{"title" => "Case", "group" => "new:#{group.id}"})
    assert case_category.group_id == group.id

    assert {:ok, %{group_d4h_id: 9, group_title: "Storage", item_type: "supply"}} =
             add(context, %{"title" => "Glow stick", "item_type" => "supply", "group" => "d4h:9"})

    assert errors(
             add(context, %{"title" => "Bag", "group" => "add", "new_group" => " vehicles "})
           ) ==
             %{new_group: ["vehicles is on the list already."]}

    assert errors(add(context, %{"title" => "Bag", "group" => "add", "new_group" => "storage"})) ==
             %{new_group: ["storage is on the list already."]}
  end

  test "refuses a name D4H won't take, one that's there, and an organization's group", context do
    taken = "is on the list already."

    assert errors(add(context, %{"title" => "", "group" => "d4h:9"})) == %{
             title: ["Enter a name."]
           }

    assert errors(add(context, %{"title" => "AB", "group" => "d4h:9"})) == %{
             title: ["Enter 3 to 80 characters."]
           }

    assert errors(add(context, %{"title" => " radio", "group" => "d4h:9"})) == %{
             title: ["radio #{taken}"]
           }

    assert errors(add(context, %{"title" => "Compartment"})) == %{group: ["Choose a group."]}

    for group <- ["d4h:10", "d4h:99", "new:99"],
        do:
          assert(
            errors(add(context, %{"title" => "Compartment", "group" => group})) == %{
              group: ["Choose a group."]
            }
          )

    assert Repo.aggregate(EquipmentBatchSetup, :count) == 0
  end
end
