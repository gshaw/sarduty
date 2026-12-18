defmodule Web.EquipmentBatchLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import App.EquipmentBatchFixtures
  import Phoenix.LiveViewTest

  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchItem
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.StartEquipmentBatch
  alias App.Repo

  setup %{conn: conn} do
    context = batch_team_fixture()
    priya = crew_fixture(context.team, "Priya Nair")
    Map.merge(context, %{conn: log_in_user(conn, context.crew.user), priya: priya})
  end

  # Both are in the crew, so 2 phones can have it open.
  defp shared_batch(%{team: team, admin: admin, crew: crew, priya: priya}) do
    {:ok, batch} =
      StartEquipmentBatch.call(
        team,
        admin,
        %{"name" => "Truck 2", "start" => "place:70"},
        [crew.member.id, priya.member.id],
        DateTime.utc_now()
      )

    batch
  end

  defp batch_path(team, batch, rest \\ ""),
    do: "/teams/#{team.subdomain}/equipment/batches/#{batch.id}#{rest}"

  defp open(conn, team, batch, rest \\ "") do
    {:ok, lv, _html} = live(conn, batch_path(team, batch, rest))
    lv
  end

  defp reload(draft), do: Repo.get!(EquipmentBatchItem, draft.id)

  test "2 phones see each other's place and new items, then come back on their own (DW4)",
       context do
    %{conn: conn, team: team, crew: crew, priya: priya} = context
    batch = shared_batch(context)
    l1 = draft_fixture(team, crew, batch, :start, "L1 · Front left")
    r1 = draft_fixture(team, crew, batch, :start, "R1")
    other = log_in_user(build_conn(), priya.user)

    start = open(conn, team, batch)
    in_l1 = open(other, team, batch, "/items/#{l1.id}")
    _ = render(start)
    assert has_element?(start, "#draft-#{l1.id}-working", "Priya Nair · In progress")
    refute has_element?(start, "#draft-#{r1.id}-working")

    # Deeper in it counts as in it.
    case_draft = draft_fixture(team, priya, batch, {:draft, l1.id}, "Radio case")
    assert has_element?(in_l1, "#draft-#{case_draft.id}")
    GenServer.stop(in_l1.pid)
    in_case = open(other, team, batch, "/items/#{case_draft.id}")
    _ = render(start)
    assert has_element?(start, "#draft-#{l1.id}-working")
    GenServer.stop(in_case.pid)

    open(conn, team, batch, "/items/#{r1.id}")

    assert {:error, {:live_redirect, %{to: mine}}} =
             live(conn, batch_path(team, batch, "?resume=true"))

    assert {:error, {:live_redirect, %{to: theirs}}} =
             live(other, batch_path(team, batch, "?resume=true"))

    assert mine == batch_path(team, batch, "/items/#{r1.id}")
    assert theirs == batch_path(team, batch, "/items/#{case_draft.id}")
  end

  test "each direct child opens, and nothing deeper shows", context do
    %{conn: conn, team: team} = context
    %{batch: batch, truck: truck, l1: l1, radio_case: radio_case} = truck_fixture(context)
    lv = open(conn, team, batch, "/items/#{truck.id}")

    assert has_element?(
             lv,
             ~s(#draft-#{l1.id} a[href="#{batch_path(team, batch, "/items/#{l1.id}")}"]),
             "Open"
           )

    refute has_element?(lv, "#draft-#{radio_case.id}")
    assert has_element?(lv, "#batch-inside-list li", "CR-102")
    assert has_element?(lv, "#batch-item", "CR-101")

    lv = open(conn, team, batch, "/items/#{radio_case.id}")

    for %{id: id} <- [truck, l1],
        do: assert(has_element?(lv, ~s(a[href="#{batch_path(team, batch, "/items/#{id}")}"])))

    assert has_element?(lv, ~s(#batch-back[href="#{batch_path(team, batch)}"]))
  end

  test "the start takes items, and isn't packed or moved", context do
    %{conn: conn, team: team} = context
    batch = batch_fixture(context)
    lv = open(conn, team, batch)
    assert has_element?(lv, "#batch-empty", "No items inside yet.")
    for id <- ~w(batch-add batch-scan), do: assert(has_element?(lv, "##{id}"))

    for id <- ~w(batch-pack batch-move batch-back batch-review batch-categories),
        do: refute(has_element?(lv, "##{id}"))
  end

  test "an item the team has shows what's in it, read only", context do
    %{conn: conn, team: team} = context
    truck = equipment_item_fixture(team, %{title: "Truck 1", d4h_equipment_id: 501})

    locker =
      equipment_item_fixture(team, %{
        title: "R1",
        d4h_equipment_id: 502,
        d4h_container_id: 501,
        location_title: nil
      })

    batch = batch_fixture(context, %{"start" => "item:501"})

    lv = open(conn, team, batch)
    assert has_element?(lv, "#existing-#{locker.id}", "R1")

    assert has_element?(
             lv,
             ~s(#batch-existing a[href="/teams/#{team.subdomain}/equipment/#{truck.id}"])
           )

    lv = open(conn, team, batch, "/existing/#{locker.id}")
    assert has_element?(lv, "#batch-add")
    for id <- ~w(batch-pack batch-move batch-change), do: refute(has_element?(lv, "##{id}"))
  end

  test "Mark packed goes to its parent, and Reopen undoes it (DW4)", context do
    %{conn: conn, team: team} = context
    %{batch: batch, l1: l1, radio_case: radio_case} = truck_fixture(context)
    lv = open(conn, team, batch, "/items/#{radio_case.id}")
    lv |> element("#batch-pack") |> render_click()
    assert_redirect(lv, batch_path(team, batch, "/items/#{l1.id}"))
    assert reload(radio_case).packed

    parent = open(conn, team, batch, "/items/#{l1.id}")
    assert has_element?(parent, "#draft-#{radio_case.id}", "Packed")

    lv = open(conn, team, batch, "/items/#{radio_case.id}")
    lv |> element("#batch-reopen") |> render_click()
    refute reload(radio_case).packed
    assert has_element?(lv, "#batch-pack")
  end

  test "a move takes what's inside, and reaches another phone (DW5)", context do
    %{conn: conn, team: team, crew: crew} = context

    %{batch: batch, truck: truck, l1: l1, radio_case: radio_case, radios: radios} =
      truck_fixture(context)

    r1 = draft_fixture(team, crew, batch, {:draft, truck.id}, "R1")
    ChangeEquipmentBatch.pack(team, crew, batch.id, radio_case.id, true, DateTime.utc_now())

    from = open(conn, team, batch, "/items/#{l1.id}")
    to = open(conn, team, batch, "/items/#{r1.id}")
    radio = open(conn, team, batch, "/items/#{hd(radios).id}")
    lv = open(conn, team, batch, "/items/#{radio_case.id}")

    lv |> element("#batch-move") |> render_click()
    # Not in itself or anything it holds.
    refute has_element?(lv, ~s(#batch-move-form option[value="draft-#{radio_case.id}"]))
    refute has_element?(lv, ~s(#batch-move-form option[value="draft-#{hd(radios).id}"]))
    lv |> form("#batch-move-form", %{to: "draft-#{r1.id}"}) |> render_submit()

    assert reload(radio_case).parent_id == r1.id
    assert reload(radio_case).packed
    for radio <- radios, do: assert(reload(radio).parent_id == radio_case.id)
    refute has_element?(from, "#draft-#{radio_case.id}")
    assert has_element?(to, "#draft-#{radio_case.id}")

    assert has_element?(radio, ~s(nav a[href="#{batch_path(team, batch, "/items/#{r1.id}")}"])) or
             has_element?(radio, ~s(a[href="#{batch_path(team, batch, "/items/#{r1.id}")}"]))

    refute has_element?(radio, ~s(a[href="#{batch_path(team, batch, "/items/#{l1.id}")}"]))
  end

  test "a forged move into itself, what it holds, or another batch changes nothing (DW5)",
       context do
    %{conn: conn, team: team, crew: crew} = context
    %{batch: batch, radio_case: radio_case, radios: [radio | _rest]} = truck_fixture(context)
    other = batch_fixture(context, %{"name" => "Other"})
    foreign = draft_fixture(team, crew, other, :start, "Foreign")
    lv = open(conn, team, batch, "/items/#{radio_case.id}")

    for to <- [
          "draft-#{radio_case.id}",
          "draft-#{radio.id}",
          "draft-#{foreign.id}",
          "item-999",
          "x"
        ] do
      render_submit(lv, "move", %{"to" => to})
      assert reload(radio_case).parent_id == radio_case.parent_id
    end
  end

  test "someone whose place is deleted goes to the batch's start", context do
    %{conn: conn, team: team, crew: crew} = context
    batch = batch_fixture(context)
    draft = draft_fixture(team, crew, batch, :start, "Bag")
    lv = open(conn, team, batch, "/items/#{draft.id}")

    {:ok, _draft} =
      ChangeEquipmentBatch.delete(team, crew, batch.id, draft.id, DateTime.utc_now())

    assert_redirect(lv, batch_path(team, batch))

    assert {:error, {:live_redirect, %{to: to}}} =
             live(conn, batch_path(team, batch, "/items/#{draft.id}"))

    assert to == batch_path(team, batch)
  end

  test "a sent or sending batch takes nothing more", context do
    %{conn: conn, team: team} = context
    %{batch: batch, l1: l1} = truck_fixture(context)
    lv = open(conn, team, batch, "/items/#{l1.id}")

    EquipmentBatch
    |> Repo.get!(batch.id)
    |> Ecto.Changeset.change(status: :needs_attention)
    |> Repo.update!()

    render_click(lv, "pack", %{})
    refute reload(l1).packed

    lv = open(conn, team, batch, "/items/#{l1.id}")
    assert has_element?(lv, "#batch-closed")

    for id <- ~w(batch-add batch-scan batch-pack batch-move batch-change batch-add-like),
        do: refute(has_element?(lv, "##{id}"))
  end

  test "Add another like names the last one, and a team admin gets the next steps", context do
    %{team: team, user: user} = context
    %{batch: batch, radio_case: radio_case, radios: radios} = truck_fixture(context)
    conn = log_in_user(build_conn(), user)
    lv = open(conn, team, batch, "/items/#{radio_case.id}")
    assert has_element?(lv, "#batch-add-like", "Add another like Radio 8")
    assert lv |> element("#batch-add-like") |> render() =~ "like=#{List.last(radios).id}"

    lv = open(conn, team, batch)
    for id <- ~w(batch-categories batch-review), do: assert(has_element?(lv, "##{id}"))
  end
end
