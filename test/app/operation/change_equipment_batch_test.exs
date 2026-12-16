defmodule App.Operation.ChangeEquipmentBatchTest do
  use App.DataCase, async: true

  import App.DataFixtures
  import App.EquipmentBatchFixtures

  alias App.Adapter.D4H
  alias App.Adapter.FileStore
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentBatchMember
  alias App.Model.EquipmentBatchPhoto
  alias App.Model.EquipmentItem
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.SaveEquipmentBatchItem
  alias App.Operation.SaveEquipmentBatchPhoto
  alias App.Repo
  alias App.ViewData.EquipmentBatchTree

  setup do
    context = batch_team_fixture()
    Map.merge(context, %{now: DateTime.utc_now(), context: context})
  end

  defp titles(tree, place), do: tree |> EquipmentBatchTree.children(place) |> Enum.map(& &1.title)

  test "moving a packed case takes its radios along, and changes only its parent (DW5)",
       context do
    %{team: team, crew: crew, now: now} = context

    %{batch: batch, truck: truck, l1: l1, radio_case: radio_case, radios: radios} =
      truck_fixture(context.context)

    {:ok, _packed} = ChangeEquipmentBatch.pack(team, crew, batch.id, radio_case.id, true, now)
    {:ok, _packed} = ChangeEquipmentBatch.pack(team, crew, batch.id, l1.id, true, now)

    assert {:ok, _moved} =
             ChangeEquipmentBatch.move(
               team,
               crew,
               batch.id,
               radio_case.id,
               {:draft, truck.id},
               now
             )

    tree = tree(team, batch)
    assert titles(tree, {:draft, truck.id}) == ["L1 · Front left", "Radio case"]
    assert titles(tree, {:draft, l1.id}) == ["AA batteries"]
    assert titles(tree, {:draft, radio_case.id}) == ["Radio 5", "Radio 6", "Radio 7", "Radio 8"]

    assert EquipmentBatchTree.path_text(tree, {:draft, hd(radios).id}) ==
             "Hall › Truck 2 › Radio case › Radio 5"

    assert for(r <- radios, do: Repo.get!(EquipmentBatchItem, r.id).version) == [1, 1, 1, 1]

    # Its own contents are as they were packed; L1's aren't.
    assert EquipmentBatchTree.draft(tree, radio_case.id).packed
    refute EquipmentBatchTree.draft(tree, l1.id).packed
  end

  test "a move that can't be read back changes nothing", context do
    %{team: team, crew: crew, now: now} = context
    %{batch: batch, l1: l1, radios: [radio | _rest]} = truck_fixture(context.context)
    other = batch_fixture(context.context, %{"name" => "Trailer"})
    elsewhere = draft_fixture(team, crew, other, :start, "Trailer")
    move = &ChangeEquipmentBatch.move(team, crew, batch.id, &1, &2, now)

    assert {:error, "An item can't go inside itself."} = move.(l1.id, {:draft, radio.id})
    assert {:error, "That place is gone." <> _} = move.(l1.id, {:draft, elsewhere.id})
    assert {:error, :deleted} = move.(elsewhere.id, :start)

    radio |> Ecto.Changeset.change(outcome: :added, d4h_id: 900) |> Repo.update!()
    assert {:error, :added} = move.(radio.id, :start)
    assert titles(tree(team, batch), :start) == ["Truck 2"]
  end

  test "deleting a radio frees its barcode, opens its case, and deletes its photos (DW19)",
       context do
    %{team: team, crew: crew, now: now} = context
    %{batch: batch, radio_case: radio_case, radios: radios} = truck_fixture(context.context)
    radio = List.last(radios)

    {:ok, photo} =
      SaveEquipmentBatchPhoto.add(
        team,
        crew,
        batch.id,
        radio.id,
        prepared_photo(),
        now
      )

    key = EquipmentBatchPhoto.key(photo, :original)
    assert {:ok, _bytes} = FileStore.get(key)
    {:ok, _packed} = ChangeEquipmentBatch.pack(team, crew, batch.id, radio_case.id, true, now)

    assert {:error, "Radio case has items inside. Move or delete them first."} =
             ChangeEquipmentBatch.delete(team, crew, batch.id, radio_case.id, now)

    assert Repo.reload!(radio_case).packed

    assert {:ok, _deleted} = ChangeEquipmentBatch.delete(team, crew, batch.id, radio.id, now)
    tree = tree(team, batch)
    assert titles(tree, {:draft, radio_case.id}) == ["Radio 5", "Radio 6", "Radio 7"]
    refute EquipmentBatchTree.draft(tree, radio_case.id).packed
    assert EquipmentItem.claim_code(team.id, "CR-107") == :ok
    assert FileStore.get(key) == {:error, :not_found}
  end

  describe "who may change a batch (DW2)" do
    setup context do
      batch = batch_fixture(context.context)
      draft = draft_fixture(context.team, context.crew, batch, :start, "Truck 2")
      Map.merge(context, %{batch: batch, draft: draft})
    end

    defp delete(context, who),
      do:
        ChangeEquipmentBatch.delete(
          context.team,
          who,
          context.batch.id,
          context.draft.id,
          context.now
        )

    test "nobody outside it, whatever their page says", context do
      %{team: team, crew: crew, admin: admin} = context
      priya = crew_fixture(team, "Priya Nair")
      other_team = batch_team_fixture()

      refused = [
        priya,
        %{priya | team_admin?: true},
        %{crew | user: priya.user},
        other_team.crew,
        %{other_team.admin | team_admin?: true}
      ]

      for who <- refused, do: assert(delete(context, who) == {:error, :gone})

      assert {:error, :viewing_as} =
               delete(context, %{
                 admin
                 | viewing_as: crew.member,
                   member: crew.member,
                   team_admin?: false
               })

      assert ChangeEquipmentBatch.delete(
               other_team.team,
               other_team.admin,
               context.batch.id,
               context.draft.id,
               context.now
             ) ==
               {:error, :gone}

      assert Repo.get(EquipmentBatchItem, context.draft.id)
    end

    test "nor a member who can't log in now, or whose team turned batches off", context do
      %{team: team, crew: crew, admin: admin} = context

      member =
        crew.member |> Repo.reload!() |> Ecto.Changeset.change(left_at: ~U[2026-01-01 00:00:00Z])

      Repo.update!(member)
      assert delete(context, crew) == {:error, :gone}

      team
      |> Repo.reload!()
      |> Ecto.Changeset.change(equipment_batches_enabled: false)
      |> Repo.update!()

      assert delete(context, admin) == {:error, :gone}
    end

    test "nor any team on SAR Duty Records", context do
      context.team
      |> Repo.reload!()
      |> Ecto.Changeset.change(d4h_api_host: D4H.records_host())
      |> Repo.update!()

      assert delete(context, context.admin) == {:error, :gone}
    end

    test "nobody while it's sending, and only a team admin once some were left out", context do
      status = fn status ->
        EquipmentBatch
        |> Repo.get!(context.batch.id)
        |> Ecto.Changeset.change(status: status)
        |> Repo.update!()
      end

      status.(:sending)
      assert delete(context, context.admin) == {:error, :closed}
      status.(:needs_attention)
      assert delete(context, context.crew) == {:error, :closed}
      assert {:ok, _deleted} = delete(context, context.admin)
    end
  end

  describe "undo/5" do
    setup context do
      batch = batch_fixture(context.context)

      first =
        draft_fixture(context.team, context.crew, batch, :start, %{
          "title" => "Radio 5",
          "barcode" => "CR-104"
        })

      last =
        draft_fixture(
          context.team,
          context.crew,
          batch,
          :start,
          %{"title" => "Radio 6", "barcode" => "CR-105"},
          like: first.id
        )

      Map.merge(context, %{batch: batch, first: first, last: last})
    end

    defp undo(context, who, draft),
      do: ChangeEquipmentBatch.undo(context.team, who, context.batch.id, draft.id, context.now)

    test "takes back the person's own last in the run, then the one before", context do
      %{crew: crew, first: first, last: last, admin: admin} = context
      assert first.run == last.run
      assert undo(context, crew, first) == {:error, :changed}
      assert undo(context, admin, last) == {:error, :changed}
      assert {:ok, %{title: "Radio 6"}} = undo(context, crew, last)
      assert EquipmentItem.claim_code(context.team.id, "CR-105") == :ok
      assert {:ok, %{title: "Radio 5"}} = undo(context, crew, first)
    end

    test "refuses one someone changed, packed, or filled since", context do
      %{team: team, crew: crew, batch: batch, last: last, now: now, admin: admin} = context
      inside = draft_fixture(team, admin, batch, {:draft, last.id}, "Battery")
      assert undo(context, crew, last) == {:error, :changed}

      {:ok, _deleted} = ChangeEquipmentBatch.delete(team, admin, batch.id, inside.id, now)
      {:ok, _packed} = ChangeEquipmentBatch.pack(team, admin, batch.id, last.id, true, now)
      assert undo(context, crew, last) == {:error, :changed}
    end
  end

  test "candidates/2 are members who log in: not retired, not bots, none with logins off" do
    team = member_logins_team_fixture()
    member_fixture(team, %{name: "Blair Novak"})
    member_fixture(team, %{name: "Alex Chen"})
    member_fixture(team, %{name: "Kiosk", not_a_person: true})
    member_fixture(team, %{name: "Left", left_at: ~U[2026-01-01 00:00:00Z]})

    now = DateTime.utc_now()

    assert team |> EquipmentBatchMember.candidates(now) |> Enum.map(& &1.name) == [
             "Alex Chen",
             "Blair Novak"
           ]

    assert EquipmentBatchMember.candidates(%{team | member_logins: false}, now) == []
  end

  test "tells the batch's open pages about each change", context do
    batch = batch_fixture(context.context)
    Phoenix.PubSub.subscribe(App.PubSub, EquipmentBatch.topic(batch))
    draft_fixture(context.team, context.crew, batch, :start, "Truck 2")
    id = batch.id
    assert_receive {:batch_changed, ^id}

    assert {:error, _changeset} =
             SaveEquipmentBatchItem.add(
               context.team,
               context.crew,
               batch.id,
               :start,
               %{"title" => ""},
               context.now
             )

    refute_receive {:batch_changed, ^id}, 10
  end
end
