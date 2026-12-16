defmodule App.Operation.RetryBatchPhotoTest do
  use App.DataCase, async: false

  import App.EquipmentBatchFixtures

  alias App.EquipmentStub
  alias App.Model.EquipmentBatchPhoto
  alias App.Operation.RetryBatchPhoto

  # Radio 5 is in D4H and its photo, refused or lost, isn't known to be.
  defp sent_without_photo(answer) do
    context = %{team: team, crew: crew} = batch_team_fixture()
    batch = batch_fixture(context)
    params = %{"title" => "Radio 5", "category" => "kind:1"}
    draft = draft_fixture(team, crew, batch, :start, params, photos: [prepared_photo()])
    stub = EquipmentStub.start(team)

    EquipmentStub.answer(stub, fn
      "POST", "/documents", _body -> answer
      _method, _path, _body -> nil
    end)

    send_batch(context, batch)
    EquipmentStub.forget(stub)
    EquipmentStub.answer(stub, fn _method, _path, _body -> nil end)
    [photo] = Repo.all(EquipmentBatchPhoto)
    Map.merge(context, %{batch: reload(batch), item: reload(draft), photo: photo, stub: stub})
  end

  defp retry(%{team: team, batch: batch, photo: photo}, who) do
    result = RetryBatchPhoto.call(team, who, batch, photo.id, DateTime.utc_now())
    wait_for_send(batch)
    result
  end

  defp reload(record), do: Repo.get!(record.__struct__, record.id)

  test "a photo D4H has is done, with nothing sent" do
    context = sent_without_photo(:lost)
    assert %{outcome: :unknown} = context.photo
    assert {:ok, _photo} = retry(context, context.admin)
    assert EquipmentStub.writes(context.stub) == []
    assert %{outcome: :added, d4h_document_id: id} = reload(context.photo)
    assert [%{"id" => ^id}] = EquipmentStub.list(context.stub, "/documents")
    assert reload(context.batch).status == :sent
  end

  test "one D4H doesn't have goes once, to the item, whatever else is on it" do
    context = sent_without_photo(503)
    target = %{"resourceType" => "Equipment", "id" => context.item.d4h_id}

    for profile <- [true, false] do
      other = %{"title" => "Radio 5 · Photo 12", "profile" => profile, "targetResource" => target}
      EquipmentStub.add(context.stub, "/documents", other)
    end

    assert {:ok, _photo} = retry(context, context.admin)
    assert [{"POST", "/documents", body}] = EquipmentStub.writes(context.stub)
    assert body["targetResourceId"] == "#{context.item.d4h_id}"
    assert body["title"] == "Radio 5 · Photo 1"
    assert reload(context.batch).status == :sent

    assert {:error, :closed} = retry(context, context.admin)
    assert length(EquipmentStub.writes(context.stub)) == 1
  end

  test "it stays as it was when D4H can't be read, or has 2 of it" do
    context = sent_without_photo(413)
    assert %{outcome: :refused} = context.photo

    for answer <- [500, :short] do
      EquipmentStub.answer(context.stub, fn
        "GET", "/documents", _body -> answer
        _method, _path, _body -> nil
      end)

      retry(context, context.admin)
      assert %{outcome: :unknown, failure: failure} = reload(context.photo)
      assert failure =~ "D4H"
    end

    EquipmentStub.answer(context.stub, fn _method, _path, _body -> nil end)
    target = %{"resourceType" => "Equipment", "id" => context.item.d4h_id}

    for _time <- 1..2 do
      same = %{"title" => "Radio 5 · Photo 1", "profile" => false, "targetResource" => target}
      EquipmentStub.add(context.stub, "/documents", same)
    end

    retry(context, context.admin)
    assert reload(context.photo).failure == "D4H has more than 1 photo with this name."
    assert EquipmentStub.writes(context.stub) == []
    assert reload(context.batch).status == :needs_attention
  end

  test "a member can't ask" do
    context = sent_without_photo(503)
    assert {:error, :gone} = retry(context, context.crew)
    assert EquipmentStub.writes(context.stub) == []
  end
end
