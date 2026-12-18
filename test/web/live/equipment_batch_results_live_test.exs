defmodule Web.EquipmentBatchResultsLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import App.EquipmentBatchFixtures
  import Phoenix.LiveViewTest

  alias App.EquipmentStub
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchPhoto
  alias App.Model.EquipmentItem
  alias App.Operation.SaveEquipmentBatchPhoto
  alias App.Repo

  setup %{conn: conn} do
    context = batch_team_fixture()
    truck = truck_fixture(context)
    stub = EquipmentStub.start(context.team)
    base = "/teams/#{context.team.subdomain}/equipment/batches/#{truck.batch.id}"

    context
    |> Map.merge(truck)
    |> Map.merge(%{conn: log_in_user(conn, context.user), stub: stub, base: base})
  end

  defp open(context) do
    {:ok, lv, _html} = live(context.conn, context.base <> "/results")
    lv
  end

  defp send_all(context), do: send_batch(context, context.batch)

  defp creates(stub),
    do: for({"POST", "/equipment", body} <- EquipmentStub.writes(stub), do: body["ref"])

  defp documents(stub),
    do: for({"POST", "/documents", body} <- EquipmentStub.writes(stub), do: body)

  defp answer(stub, title, answer) do
    EquipmentStub.answer(stub, fn
      "POST", "/equipment", %{"ref" => ^title} -> answer
      _method, _path, _body -> nil
    end)
  end

  defp photo(%{team: team, crew: crew, batch: batch}, draft) do
    {:ok, photo} =
      SaveEquipmentBatchPhoto.add(
        team,
        crew,
        batch.id,
        draft.id,
        prepared_photo(),
        DateTime.utc_now()
      )

    photo
  end

  test "says what was added and links each item", context do
    send_all(context)
    lv = open(context)
    assert has_element?(lv, "#batch-result", "8 items added")
    assert has_element?(lv, "#batch-result", "8 of 8 items are in D4H.")
    refute has_element?(lv, "#batch-left")
    assert has_element?(lv, "#finish-later", "Back to equipment")
    lv |> element("#view-items", "View all 8 items") |> render_click()

    for draft <- tree(context.team, context.batch).drafts do
      item = Repo.get_by!(EquipmentItem, d4h_equipment_id: draft.d4h_id)

      assert has_element?(
               lv,
               ~s(#added-#{draft.id} a[href="/teams/#{context.team.subdomain}/equipment/#{item.id}"])
             )
    end
  end

  test "offers contents checks for what it filled, when checklists are on", context do
    send_all(context)
    refute has_element?(open(context), "#set-up-checks")
    context.team |> Ecto.Changeset.change(checklists_enabled: true) |> Repo.update!()
    lv = open(context)

    {:ok, form, _html} =
      lv |> element("#set-up-checks") |> render_click() |> follow_redirect(context.conn)

    assert has_element?(form, ~s(input[type=checkbox][name*="contents"][checked]))
    for title <- ["Truck 2", "L1 · Front left", "Radio case"], do: assert(render(form) =~ title)
  end

  test "the send goes on with its page closed, and progress follows it (DW14)", context do
    test = self()

    EquipmentStub.answer(context.stub, fn
      "POST", "/equipment", %{"ref" => "Radio case"} ->
        send(test, {:waiting, self()})
        receive do: (:go -> nil), after: (5000 -> nil)

      _method, _path, _body ->
        nil
    end)

    {:ok, review, _html} = live(context.conn, context.base <> "/review")
    review |> element("#send-batch") |> render_click()
    assert_redirect(review, context.base <> "/results")
    assert_receive {:waiting, sender}, 2000

    lv = open(context)
    assert has_element?(lv, "#batch-sending", "Sending 2 of 8 items")
    refute has_element?(lv, "#batch-result")
    send(sender, :go)
    wait_for_send(context.batch)
    _ = :sys.get_state(lv.pid)
    assert has_element?(lv, "#batch-result", "8 items added")
    assert length(creates(context.stub)) == 8
  end

  test "a refusal names what's left, and only that is sent next (DW14)", context do
    answer(context.stub, "Radio case", 400)
    send_all(context)
    lv = open(context)
    assert has_element?(lv, "#batch-result", "2 items added")
    assert has_element?(lv, "#item-#{context.radio_case.id}", "Radio case")
    assert has_element?(lv, "#item-#{hd(context.radios).id}", "Not sent yet.")
    refute has_element?(lv, "#find-item-#{context.radio_case.id}")
    assert has_element?(lv, "#finish-later", "Finish later")

    answer(context.stub, "nothing", nil)
    EquipmentStub.forget(context.stub)

    {:ok, review, _html} =
      lv |> element("#review-rest") |> render_click() |> follow_redirect(context.conn)

    review |> element("#send-batch", "Send 6 items") |> render_click()
    wait_for_send(context.batch)

    assert context.stub |> creates() |> Enum.sort() ==
             Enum.sort(["Radio case", "AA batteries" | Enum.map(context.radios, & &1.title)])

    assert has_element?(open(context), "#batch-result", "8 items added")
  end

  test "an answer that never came is found by another admin, and never sent again (DW14)",
       context do
    answer(context.stub, "Radio case", :lost)
    send_all(context)
    answer(context.stub, "nothing", nil)

    other = App.AccountsFixtures.user_fixture()
    manager_fixture(context.team, %{email: other.email, name: "Jordan Lee"})
    context = %{context | conn: log_in_user(build_conn(), other)}

    {:ok, review, _html} = live(context.conn, context.base <> "/review")
    assert has_element?(review, "#send-batch[disabled]")

    lv = open(context)
    id = context.radio_case.id
    assert has_element?(lv, "#batch-unsettled")
    refute has_element?(lv, "#confirm-missing")
    lv |> element("#find-item-#{id}") |> render_click()
    render_async(lv)

    [%{"id" => d4h_id}] =
      for item <- EquipmentStub.list(context.stub, "/equipment"),
          item["ref"] == "Radio case",
          do: item

    assert has_element?(lv, "#match-#{d4h_id}", "Hall › Truck 2 › L1 · Front left")
    # With a match there, missing isn't offered, or taken.
    refute has_element?(lv, "#confirm-missing")
    render_click(lv, "missing", %{})
    assert Repo.reload!(context.radio_case).outcome == :unknown

    lv |> element("#find-item-#{id}") |> render_click()
    render_async(lv)
    lv |> element("#use-match-#{d4h_id}") |> render_click()
    assert %{outcome: :added, d4h_id: ^d4h_id} = Repo.reload!(context.radio_case)

    EquipmentStub.forget(context.stub)
    send_all(context)
    refute "Radio case" in creates(context.stub)
    assert Repo.get!(EquipmentBatch, context.batch.id).status == :sent
  end

  test "one it doesn't have is missing only once someone says so", context do
    answer(context.stub, "Radio case", :dropped)
    send_all(context)
    lv = open(context)
    lv |> element("#find-item-#{context.radio_case.id}") |> render_click()
    render_async(lv)
    assert has_element?(lv, "#matches", "D4H has nothing like Radio case now.")
    lv |> element("#confirm-missing", "I checked. It is missing.") |> render_click()
    assert Repo.reload!(context.radio_case).outcome == :unsent
    refute has_element?(lv, "#batch-unsettled")
  end

  describe "a photo that didn't go (DW15)" do
    setup context do
      first = hd(context.radios)
      for draft <- [context.truck, context.radio_case, context.l1], do: photo(context, draft)
      left = photo(context, first)

      EquipmentStub.answer(context.stub, fn
        "POST", "/documents", %{"title" => "Radio 5" <> _} -> 503
        _method, _path, _body -> nil
      end)

      send_all(context)
      EquipmentStub.answer(context.stub, fn _method, _path, _body -> nil end)
      EquipmentStub.forget(context.stub)
      %{left: left, first: Repo.reload!(first)}
    end

    test "leaves its item added, and says where the photo is", context do
      lv = open(context)
      assert has_element?(lv, "#batch-result", "8 items added")
      assert has_element?(lv, "#batch-photos-sent", "3 of 4 photos went through.")

      for text <- [
            "Radio 5",
            "CR-104",
            "Hall › Truck 2 › L1 · Front left › Radio case",
            "The photo is saved in SAR Duty."
          ],
          do: assert(has_element?(lv, "#photo-#{context.left.id}", text))

      assert has_element?(
               lv,
               ~s(#photo-#{context.left.id} img[src*="/photos/#{context.left.id}"])
             )

      assert has_element?(open(context), "#photo-#{context.left.id} a", "View item")
    end

    test "goes once on Retry photo, to the saved item", context do
      lv = open(context)
      lv |> element("#retry-photo-#{context.left.id}") |> render_click()
      wait_for_send(context.batch)
      assert [%{"targetResourceId" => id}] = documents(context.stub)
      assert id == "#{context.first.d4h_id}"
      assert creates(context.stub) == []
      lv = open(context)
      refute has_element?(lv, "#retry-photo-#{context.left.id}")
      assert has_element?(lv, "#batch-photos-sent", "4 of 4 photos went through.")
    end

    test "is marked sent when D4H has it, and waits when D4H can't be read", context do
      EquipmentStub.answer(context.stub, fn _method, path, _body ->
        if path == "/documents", do: 500
      end)

      lv = open(context)
      lv |> element("#retry-photo-#{context.left.id}") |> render_click()
      wait_for_send(context.batch)
      assert documents(context.stub) == []
      assert has_element?(open(context), "#retry-photo-#{context.left.id}")

      EquipmentStub.answer(context.stub, fn _method, _path, _body -> nil end)
      photo = Repo.get!(EquipmentBatchPhoto, context.left.id)

      EquipmentStub.add(context.stub, "/documents", %{
        "title" => photo.title,
        "profile" => true,
        "fileExt" => "jpeg",
        "fileType" => "image/jpeg",
        "targetResource" => %{"resourceType" => "Equipment", "id" => context.first.d4h_id}
      })

      lv = open(context)
      lv |> element("#retry-photo-#{context.left.id}") |> render_click()
      wait_for_send(context.batch)
      assert documents(context.stub) == []
      assert %{outcome: :added} = Repo.get!(EquipmentBatchPhoto, context.left.id)
    end
  end

  test "each item's page has its whole way there, and what's directly in it (DW16)", context do
    send_all(context)
    equipment = "/teams/#{context.team.subdomain}/equipment/"
    item = &Repo.get_by!(EquipmentItem, team_id: context.team.id, title: &1).id
    {:ok, radio, _html} = live(context.conn, equipment <> "#{item.("Radio 5")}")

    assert has_element?(radio, "#item-where", "Hall › Truck 2 › L1 · Front left › Radio case")

    {:ok, l1, _html} = live(context.conn, equipment <> "#{item.("L1 · Front left")}")

    for title <- ["Radio case", "AA batteries"],
        do: assert(has_element?(l1, ~s(a[href="#{equipment}#{item.(title)}"])))

    refute has_element?(l1, ~s(a[href="#{equipment}#{item.("Radio 5")}"]))
  end

  test "a draft's results are its review", context do
    to = context.base <> "/review"
    assert {:error, {:live_redirect, %{to: ^to}}} = live(context.conn, context.base <> "/results")
  end
end
