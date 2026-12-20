defmodule App.Operation.SaveEquipmentBatchPhotoTest do
  # Not async: tests change the file store's config.
  use App.DataCase, async: false

  import App.DataFixtures
  import App.EquipmentBatchFixtures

  alias App.Adapter.FileStore
  alias App.FileStoreOff
  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentBatchPhoto
  alias App.Operation.CheckBatchPhoto
  alias App.Operation.DeleteTeam
  alias App.Operation.SaveEquipmentBatchItem
  alias App.Operation.SaveEquipmentBatchPhoto
  alias App.Repo
  alias App.ViewData.EquipmentBatchTree

  setup do
    context = batch_team_fixture()
    batch = batch_fixture(context)
    Map.merge(context, %{batch: batch, now: DateTime.utc_now()})
  end

  defp photos(context), do: context.team |> tree(context.batch) |> EquipmentBatchTree.photos()

  defp stored?(photo),
    do: match?({:ok, _bytes}, photo |> EquipmentBatchPhoto.key(:original) |> FileStore.get())

  test "keeps photos in order, and a retake replaces only the one chosen (DW6)", context do
    %{team: team, crew: crew, batch: batch, now: now} = context

    draft =
      draft_fixture(team, crew, batch, :start, "Radio case",
        photos: [prepared_photo(), prepared_photo(50, 40)]
      )

    {:ok, third} =
      SaveEquipmentBatchPhoto.add(team, crew, batch.id, draft.id, prepared_photo(), now)

    assert [first, second, ^third] = context |> photos() |> Enum.map(&%{&1 | user: third.user})
    assert Enum.map([first, second, third], & &1.position) == [1, 2, 3]
    assert context |> photos() |> Enum.map(& &1.state) == [:ready, :ready, :ready]

    {:ok, retaken} =
      SaveEquipmentBatchPhoto.replace(
        team,
        crew,
        batch.id,
        second.id,
        prepared_photo(60, 50),
        now
      )

    assert context |> photos() |> Enum.map(& &1.id) == [first.id, retaken.id, third.id]
    refute stored?(second)
    assert stored?(first) and stored?(retaken)
  end

  test "keeps no location or camera data, and refuses a file that isn't a photo", context do
    assert {:error, "Select a photo."} = SaveEquipmentBatchPhoto.prepare(pdf_fixture(), "a.pdf")
    assert {:error, "Select a photo."} = SaveEquipmentBatchPhoto.prepare("hello", "a.jpg")

    draft_fixture(context.team, context.crew, context.batch, :start, "Case",
      photos: [prepared_photo()]
    )

    {:ok, bytes} =
      context |> photos() |> hd() |> EquipmentBatchPhoto.key(:original) |> FileStore.get()

    refute bytes =~ "Exif"
  end

  test "a store that refuses saves nothing, and leaves the photo that's there", context do
    %{team: team, crew: crew, batch: batch, now: now} = context
    draft = draft_fixture(team, crew, batch, :start, "Case", photos: [prepared_photo()])
    [photo] = photos(context)
    prepared = prepared_photo()
    FileStoreOff.use_s3()

    Req.Test.stub(
      FileStore,
      &Plug.Conn.send_resp(&1, 503, "<Error><Code>SlowDown</Code></Error>")
    )

    failed = {:error, "SAR Duty could not keep the photo. Try again."}

    assert SaveEquipmentBatchPhoto.replace(team, crew, batch.id, photo.id, prepared, now) ==
             failed

    assert SaveEquipmentBatchPhoto.add(team, crew, batch.id, draft.id, prepared, now) == failed

    assert SaveEquipmentBatchItem.add_with_photos(
             team,
             crew,
             batch.id,
             :start,
             %{"title" => "Saw"},
             now,
             photos: [prepared]
           ) == failed

    assert context |> photos() |> Enum.map(& &1.id) == [photo.id]
    assert Repo.aggregate(EquipmentBatchItem, :count) == 1
  end

  test "someone outside the batch adds none, and leaves no file behind", context do
    %{team: team, crew: crew, batch: batch, now: now} = context
    draft = draft_fixture(team, crew, batch, :start, "Case")
    priya = crew_fixture(team, "Priya Nair")
    dir = Application.fetch_env!(:sarduty, FileStore)[:dir]
    files = fn -> Path.wildcard("#{dir}/teams/#{team.id}/batch-photo/*/*") end
    before = files.()

    assert {:error, :gone} =
             SaveEquipmentBatchPhoto.add(team, priya, batch.id, draft.id, prepared_photo(), now)

    assert photos(context) == []
    assert files.() == before
  end

  describe "the virus check" do
    setup context do
      FileStoreOff.use_s3()
      config = Application.fetch_env!(:sarduty, FileStore)
      Application.put_env(:sarduty, FileStore, Keyword.put(config, :virus_check, true))
      test = self()

      Req.Test.stub(FileStore, fn conn ->
        send(test, {conn.method, conn.request_path})
        answer = Process.get(:scan)

        tag =
          if answer,
            do: "<Tag><Key>GuardDutyMalwareScanStatus</Key><Value>#{answer}</Value></Tag>",
            else: ""

        Plug.Conn.send_resp(
          conn,
          if(conn.method == "DELETE", do: 204, else: 200),
          "<Tagging><TagSet>#{tag}</TagSet></Tagging>"
        )
      end)

      draft =
        draft_fixture(context.team, context.crew, context.batch, :start, "Case",
          photos: [prepared_photo()]
        )

      [photo] = photos(context)
      %{draft: draft, photo: photo}
    end

    test "holds a photo back until it's clean", %{photo: photo, now: now} = context do
      assert photo.state == :checking
      problems = fn -> context.team |> tree(context.batch) |> EquipmentBatchTree.problems() end
      assert "A photo is still being checked for viruses." in problems.().drafts[context.draft.id]
      assert {:waiting, 5} = CheckBatchPhoto.call(photo.id, now, now)

      Process.put(:scan, "NO_THREATS_FOUND")
      assert CheckBatchPhoto.call(photo.id, now, now) == :ok
      assert [%{state: :ready}] = photos(context)
      assert problems.().drafts[context.draft.id] == ["Choose a category."]
    end

    test "deletes one with a virus and keeps its place for another",
         %{photo: photo, now: now} = context do
      Process.put(:scan, "THREATS_FOUND")
      assert CheckBatchPhoto.call(photo.id, now, now) == :ok
      assert [%{state: :refused}] = photos(context)
      assert context.team |> tree(context.batch) |> EquipmentBatchTree.unsent_photos() == []
      path = "/" <> EquipmentBatchPhoto.key(photo, :original)
      assert_received {"DELETE", ^path}
    end
  end

  test "deleting the team deletes its batches and their photos (DW6)", context do
    draft_fixture(context.team, context.crew, context.batch, :start, "Case",
      photos: [prepared_photo()]
    )

    truck_fixture(context)
    [photo | _rest] = photos(context)

    {:ok, _deleted} = DeleteTeam.purge(context.team, reason: :admin)
    assert Repo.aggregate(EquipmentBatchItem, :count) == 0
    assert Repo.aggregate(EquipmentBatchPhoto, :count) == 0
    # The sandbox never commits, so check the keys the commit would.
    assert Repo.query!("SET CONSTRAINTS ALL IMMEDIATE")
    refute stored?(photo)
  end
end
