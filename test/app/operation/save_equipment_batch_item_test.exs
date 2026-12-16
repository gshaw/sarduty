defmodule App.Operation.SaveEquipmentBatchItemTest do
  use App.DataCase, async: true

  import App.DataFixtures
  import App.EquipmentBatchFixtures

  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentLabel
  alias App.Operation.ReserveLabels
  alias App.Operation.SaveEquipmentBatchItem
  alias App.Repo
  alias App.ViewModel.EquipmentBatchItemFormViewModel

  setup do
    context = batch_team_fixture()
    batch = batch_fixture(context)
    Map.merge(context, %{now: DateTime.utc_now(), context: context, batch: batch})
  end

  defp add(context, params, opts \\ []) do
    %{team: team, crew: crew, batch: batch, now: now} = context
    SaveEquipmentBatchItem.add(team, crew, batch.id, Keyword.get(opts, :in, :start), params, now)
  end

  defp errors({:error, %Ecto.Changeset{} = changeset}), do: errors_on(changeset)

  describe "claiming a code (DW3, DW7)" do
    test "takes a reserved or free code, and no other sheet prints it again", context do
      %{team: team, user: user, now: now} = context

      {:ok, _run} =
        ReserveLabels.call(team, user, %{"prefix" => "CR-", "first_number" => "101"}, now)

      assert {:ok, %{code_key: "cr-101"}} =
               add(context, %{"title" => "Truck 2", "barcode" => "CR-101"})

      assert {:ok, _draft} = add(context, %{"title" => "Trailer", "barcode" => "CR-900"})
      assert team.id |> EquipmentLabel.taken_keys() |> MapSet.member?("cr-900")
    end

    test "refuses one on another draft, in this batch or another, ignoring case and spaces",
         context do
      {:ok, draft} = add(context, %{"title" => "Radio 5", "barcode" => "CR-104"})
      other = batch_fixture(context.context, %{"name" => "Trailer"})
      taken = %{barcode: ["This barcode is already in use."]}

      assert errors(add(context, %{"title" => "Radio 6", "barcode" => " cr-104 "})) == taken

      assert errors(
               add(%{context | batch: other}, %{"title" => "Radio 6", "barcode" => "CR-104"})
             ) == taken

      assert {:taken, %EquipmentBatchItem{}} = EquipmentItem.claim_code(context.team.id, "CR-104")
      assert EquipmentItem.claim_code(context.team.id, "CR-104", draft) == :ok
    end

    test "refuses one on an item of any status, and takes its serial", context do
      equipment_item_fixture(context.team, %{
        title: "Radio 2",
        barcode: "CR-003",
        serial: "APX-1",
        status: "lost"
      })

      assert errors(add(context, %{"title" => "Radio 6", "barcode" => "cr-003"})) ==
               %{barcode: ["Radio 2 has this barcode."]}

      assert {:ok, _draft} = add(context, %{"title" => "Radio 6", "barcode" => "APX-1"})
    end

    test "takes a UPC and its EAN with a 0 in front as one code", context do
      {:ok, _draft} = add(context, %{"title" => "Pump", "barcode" => "012345678905"})

      assert %{barcode: _taken} =
               errors(add(context, %{"title" => "Pump 2", "barcode" => "0012345678905"}))

      equipment_item_fixture(context.team, %{title: "Saw", barcode: "0111111111117"})

      assert %{barcode: ["Saw has this barcode."]} =
               errors(add(context, %{"title" => "Saw 2", "barcode" => "111111111117"}))
    end

    test "holds each code once a team in the database, and any number with none", context do
      {:ok, draft} = add(context, %{"title" => "Radio 5", "barcode" => "CR-104"})
      assert {:ok, %{code_key: nil}} = add(context, %{"title" => "Rope"})
      assert {:ok, %{code_key: nil}} = add(context, %{"title" => "Rope 2", "barcode" => "  "})

      assert_raise Ecto.ConstraintError, fn ->
        Repo.insert!(%{
          draft
          | id: nil,
            __meta__:
              %Ecto.Schema.Metadata{} |> Map.merge(draft.__meta__) |> Map.put(:state, :built)
        })
      end
    end
  end

  describe "a count of supplies (DW11)" do
    test "is one record, with one expiry", context do
      assert {:ok, %{quantity: 24, expires_on: ~D[2031-03-01]}} =
               add(context, %{
                 "title" => "AA batteries",
                 "category" => "kind:3",
                 "quantity" => "24",
                 "expires_on" => "2031-03-01"
               })

      assert {:ok, %{quantity: 2}} = add(context, %{"title" => "Glow sticks", "quantity" => "2"})
    end

    test "is a whole number, 1 or more", context do
      for quantity <- ["0", "-1", "1.5", "", "two"] do
        params = %{"title" => "AA batteries", "category" => "kind:3", "quantity" => quantity}
        assert errors(add(context, params)) == %{quantity: ["Enter a whole number, 1 or more."]}
      end
    end

    test "is never equipment, and has no code of its own", context do
      assert errors(
               add(context, %{"title" => "Radios", "category" => "kind:1", "quantity" => "4"})
             ) ==
               %{quantity: ["Only a Supply category takes more than 1."]}

      assert %{barcode: [_], serial: [_]} =
               errors(
                 add(context, %{
                   "title" => "AA",
                   "category" => "kind:3",
                   "quantity" => "4",
                   "barcode" => "1",
                   "serial" => "2"
                 })
               )
    end
  end

  test "takes no category yet, and only one the team has", context do
    assert {:ok, %{d4h_kind_id: nil, category_id: nil}} = add(context, %{"title" => "Truck 2"})

    assert errors(add(context, %{"title" => "A", "category" => "kind:99"})) == %{
             category: ["Choose a category."]
           }

    assert errors(add(context, %{"title" => "A", "category" => "new:99"})) == %{
             category: ["Choose a category."]
           }

    assert %{brand: ["Enter the model's brand."]} =
             errors(add(context, %{"title" => "A", "model" => "APX 900"}))

    assert errors(add(context, %{"title" => " "})) == %{title: ["Enter a name."]}
  end

  test "opens the packed item it's added to, and takes nothing inside a count", context do
    {:ok, truck} = add(context, %{"title" => "Truck 2"})
    truck |> Ecto.Changeset.change(packed: true) |> Repo.update!()
    {:ok, _l1} = add(context, %{"title" => "L1"}, in: {:draft, truck.id})
    refute Repo.reload!(truck).packed

    {:ok, batteries} = add(context, %{"title" => "AA", "category" => "kind:3", "quantity" => "4"})

    assert {:error, "An item with a quantity above 1" <> _} =
             add(context, %{"title" => "B"}, in: {:draft, batteries.id})
  end

  describe "change/8" do
    defp change(context, draft, version, params) do
      %{team: team, crew: crew, batch: batch, now: now} = context
      form = EquipmentBatchItemFormViewModel.from_draft(draft)
      SaveEquipmentBatchItem.change(team, crew, batch.id, draft.id, version, form, params, now)
    end

    test "saves a change once, and refuses one made from an older copy", context do
      {:ok, draft} =
        add(context, %{"title" => "Radio 5", "barcode" => "CR-104", "serial" => "APX-1"})

      assert {:ok, changed} =
               change(context, draft, 1, %{"title" => "Radio 9", "barcode" => "CR-104"})

      assert {changed.title, changed.serial, changed.version} == {"Radio 9", "APX-1", 2}
      assert change(context, draft, 1, %{"title" => "Radio 10"}) == {:error, :changed}
    end

    test "never resets a quantity when the category changes", context do
      {:ok, draft} = add(context, %{"title" => "AA", "category" => "kind:3", "quantity" => "24"})
      assert %{quantity: [_]} = errors(change(context, draft, 1, %{"category" => "kind:1"}))
      assert {:ok, %{quantity: 24}} = change(context, draft, 1, %{"category" => ""})
    end

    test "won't count an item with others inside", context do
      {:ok, box} = add(context, %{"title" => "Box"})
      {:ok, _pump} = add(context, %{"title" => "Pump"}, in: {:draft, box.id})

      assert %{quantity: ["This item has others inside." <> _]} =
               errors(change(context, box, 1, %{"quantity" => "2"}))
    end
  end

  test "the next like one keeps its category, brand, and model, and counts its name on (DW8)" do
    next = fn fields ->
      %EquipmentBatchItem{
        quantity: 24,
        barcode: "CR-1",
        serial: "S",
        notes: "n",
        expires_on: ~D[2031-01-01]
      }
      |> struct!(fields)
      |> EquipmentBatchItemFormViewModel.next()
    end

    radio = next.(title: "Radio 5", d4h_kind_id: 1, brand: "Motorola", model: "APX 900")

    assert {radio.title, radio.category, radio.brand, radio.model} ==
             {"Radio 6", "kind:1", "Motorola", "APX 900"}

    assert {radio.barcode, radio.serial, radio.notes, radio.expires_on, radio.quantity} ==
             {nil, nil, nil, nil, 1}

    assert next.(title: "Helmet 09").title == "Helmet 10"
    assert next.(title: "Rope bag").title == "Rope bag"
  end
end
