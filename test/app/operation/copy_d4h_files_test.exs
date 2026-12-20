defmodule App.Operation.CopyD4HFilesTest do
  use App.DataCase

  import App.DataFixtures

  alias App.Adapter.D4H
  alias App.EquipmentBatchFixtures
  alias App.EquipmentStub
  alias App.Model.Activity
  alias App.Model.D4HFileCopy
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
  alias App.Model.RecordFile
  alias App.Operation.CopyD4HFiles
  alias App.Operation.RefreshD4HData.UpsertEquipmentItems
  alias App.Worker.RefreshTeamDataWorker
  alias Web.Components.Files

  defp document(attrs) do
    struct!(
      %D4H.Document{
        d4h_document_id: 1,
        title: "Manual",
        file_extension: "pdf",
        file_type: "application/pdf",
        file_size: 1_000,
        target_kind: :event,
        d4h_target_id: 10,
        restricted?: false,
        created_at: ~U[2019-03-04 17:02:00.000000Z]
      },
      attrs
    )
  end

  describe "plan/3" do
    @event %Activity{id: 1, team_id: 1, activity_kind: "event"}
    @records %{{:event, 10} => @event}

    test "copies a photo or a PDF on a record the team has, not copied before" do
      pdf = document(%{})
      photo = document(%{d4h_document_id: 2, file_type: "image/heic", file_extension: "HEIC"})

      assert CopyD4HFiles.plan([pdf, photo], @records, MapSet.new()) ==
               [{pdf, @event}, {photo, @event}]
    end

    test "leaves out one copied before, even when it's gone here since" do
      assert CopyD4HFiles.plan([document(%{})], @records, MapSet.new([1])) == []
    end

    test "leaves out a record the team doesn't have, or of another kind with that id" do
      docs = [
        document(%{d4h_target_id: 11}),
        document(%{target_kind: :exercise}),
        document(%{target_kind: nil})
      ]

      assert CopyD4HFiles.plan(docs, @records, MapSet.new()) == []
    end

    test "leaves out an activity with logged time, and a deleted one" do
      chores = %{@event | logged_minutes: 90}
      deleted = %{@event | deleted_at: ~U[2026-01-01 00:00:00Z]}

      for record <- [chores, deleted],
          do:
            assert(
              CopyD4HFiles.plan([document(%{})], %{{:event, 10} => record}, MapSet.new()) == []
            )
    end

    test "leaves out a file over 100 MB, and takes any type" do
      big = document(%{file_size: CopyD4HFiles.max_bytes() + 1})
      sheet = document(%{file_type: "application/vnd.ms-excel", file_extension: "xlsx"})

      assert CopyD4HFiles.plan([big, sheet], @records, MapSet.new()) ==
               [{sheet, @records[{:event, 10}]}]
    end

    test "copies to an item and a model" do
      item = %EquipmentItem{id: 2, team_id: 1}
      model = %EquipmentModel{id: 3, team_id: 1}
      records = %{{:equipment_item, 20} => item, {:equipment_model, 30} => model}
      on_item = document(%{target_kind: :equipment_item, d4h_target_id: 20})
      on_model = document(%{d4h_document_id: 2, target_kind: :equipment_model, d4h_target_id: 30})

      assert CopyD4HFiles.plan([on_item, on_model], records, MapSet.new()) ==
               [{on_item, item}, {on_model, model}]
    end
  end

  describe "row/3 and name/1" do
    test "added when D4H got it, by the member D4H names, and restricted as D4H says" do
      doc = document(%{restricted?: true, d4h_created_by_member_id: 500})
      row = CopyD4HFiles.row(doc, %Activity{id: 7, team_id: 3}, %{500 => 42})

      assert %RecordFile{activity_id: 7, team_id: 3, member_id: 42, admins_only: true} = row
      assert row.inserted_at == ~U[2019-03-04 17:02:00.000000Z]
      assert row.d4h_document_id == 1
      assert row.added_by_user_id == nil
    end

    test "nobody when the team has no member D4H names" do
      doc = document(%{d4h_created_by_member_id: 500})
      assert CopyD4HFiles.row(doc, %EquipmentModel{id: 7, team_id: 3}, %{}).member_id == nil
    end

    test "D4H's title, with its extension when the title lacks it" do
      name = &(&1 |> document() |> CopyD4HFiles.name())

      assert name.(%{title: "Manual"}) == "Manual.pdf"
      assert name.(%{title: "Manual.PDF"}) == "Manual.PDF"
      assert name.(%{title: "Truck", file_extension: nil}) == "Truck"
      assert name.(%{title: "  "}) == "File.pdf"
    end
  end

  describe "a full refresh" do
    setup do
      team = team_fixture(%{files_enabled: true, d4h_access_key: "key", d4h_team_id: 77})
      member = member_fixture(team)

      kinds = ~w(event exercise incident)
      activities = Map.new(kinds, &{&1, activity_fixture(team, %{activity_kind: &1})})
      item = equipment_item_fixture(team)

      model =
        Repo.insert!(%EquipmentModel{
          team_id: team.id,
          d4h_model_id: 900,
          d4h_brand_id: 1,
          title: "F-550"
        })

      %{team: team, member: member, activities: activities, item: item, model: model}
    end

    defp d4h_doc(id, target_type, target_id, attrs) do
      Map.merge(
        %{
          "id" => id,
          "title" => "File #{id}",
          "fileExt" => "pdf",
          "fileType" => "application/pdf",
          "fileSize" => 2_000,
          "restricted" => "UNRESTRICTED",
          "profile" => 0,
          "createdAt" => "2019-03-04T17:02:00.000Z",
          "createdBy" => %{"id" => 1, "resourceType" => "Team"},
          "targetResource" => %{"id" => target_id, "resourceType" => target_type}
        },
        attrs
      )
    end

    # D4H's answers: `docs` for the lists, by target type, a main photo in both the
    # profile list and the other one, and each file's bytes. Tells the test each request.
    defp stub_d4h(docs, bytes) do
      test = self()

      Req.Test.stub(D4H, fn conn ->
        conn = Plug.Conn.fetch_query_params(conn)
        send(test, {:d4h, conn.method, conn.request_path, conn.query_params})

        case conn.path_info |> Enum.take(-3) do
          ["documents", id, "download"] ->
            conn
            |> Plug.Conn.put_resp_content_type("application/octet-stream")
            |> Plug.Conn.send_resp(200, Map.fetch!(bytes, String.to_integer(id)))

          [_, _, "documents"] ->
            results = listed(docs, conn.query_params)

            Req.Test.json(conn, %{
              "results" => results,
              "totalSize" => length(results),
              "page" => 0
            })

          _other ->
            Req.Test.json(conn, %{"results" => [], "totalSize" => 0, "page" => 0})
        end
      end)
    end

    # A type's documents: with `profile=true` its main photos, and without, all of them.
    defp listed(docs, %{"target_resource_type" => type} = query) do
      profile = query["profile"]

      Enum.filter(docs, fn doc ->
        doc["targetResource"]["resourceType"] == type and
          (doc["profile"] == 1 or profile != "true")
      end)
    end

    defp files, do: RecordFile |> order_by(:d4h_document_id) |> Repo.all()

    test "copies a file on each kind of record, once, as D4H describes it", ctx do
      %{team: team, activities: activities} = ctx

      by_member = %{
        "createdBy" => %{"id" => ctx.member.d4h_member_id, "resourceType" => "Member"}
      }

      docs = [
        d4h_doc(1, "Event", activities["event"].d4h_activity_id, by_member),
        d4h_doc(2, "Exercise", activities["exercise"].d4h_activity_id, %{"title" => "Map.pdf"}),
        d4h_doc(3, "Incident", activities["incident"].d4h_activity_id, %{
          "restricted" => "RESTRICTED"
        }),
        d4h_doc(4, "Equipment", ctx.item.d4h_equipment_id, %{
          "title" => "Truck",
          "fileExt" => "jpg",
          "fileType" => "image/jpeg",
          "profile" => 1
        }),
        d4h_doc(5, "EquipmentModel", 900, %{"restricted" => nil})
      ]

      pdf = pdf_fixture(1)
      bytes = %{1 => pdf, 2 => pdf, 3 => pdf, 4 => located_jpeg_fixture(400, 300), 5 => pdf}
      stub_d4h(docs, bytes)

      assert {:ok, %{copied: 5}} = CopyD4HFiles.call(team.id)

      assert [one, two, three, four, five] = files()

      assert {one.activity_id, one.name, one.member_id} ==
               {activities["event"].id, "File 1.pdf", ctx.member.id}

      assert one.inserted_at == ~U[2019-03-04 17:02:00.000000Z]
      refute one.admins_only
      assert {two.activity_id, two.name} == {activities["exercise"].id, "Map.pdf"}
      assert {three.activity_id, three.admins_only} == {activities["incident"].id, true}
      assert {four.equipment_item_id, four.kind, four.name} == {ctx.item.id, :photo, "Truck.jpg"}
      # A main photo D4H listed twice comes once.
      assert length(for f <- files(), f.equipment_item_id == ctx.item.id, do: f) == 1
      # Not said to be unrestricted.
      assert {five.equipment_model_id, five.admins_only} == {ctx.model.id, true}

      for file <- [one, four], {:ok, _bytes} <- record_file_bytes(file), do: :ok

      assert Files.added_by([%{five | member: nil, added_by_user: nil}], team, DateTime.utc_now()) ==
               %{five.id => "D4H"}

      requests = collect_requests()
      assert Enum.all?(requests, fn {method, _path, _query} -> method == "GET" end)
      refute Enum.any?(requests, fn {_method, path, _query} -> path =~ "/image" end)

      assert {:ok, %{copied: 0}} = CopyD4HFiles.call(team.id)
      assert length(files()) == 5
    end

    test "a file deleted or changed here doesn't come back", ctx do
      event = ctx.activities["event"]

      stub_d4h(
        [
          d4h_doc(1, "Event", event.d4h_activity_id, %{}),
          d4h_doc(2, "Event", event.d4h_activity_id, %{})
        ],
        %{1 => pdf_fixture(1), 2 => pdf_fixture(1)}
      )

      assert {:ok, %{copied: 2}} = CopyD4HFiles.call(ctx.team.id)
      [first, second] = files()
      Repo.delete!(first)
      second |> RecordFile.access_changeset(true) |> Repo.update!()

      assert {:ok, %{copied: 0}} = CopyD4HFiles.call(ctx.team.id)
      assert [%{id: id, admins_only: true}] = files()
      assert id == second.id
    end

    test "copies nothing from other records, nor a file over 100 MB", ctx do
      chores = chore_activity_fixture(ctx.team, [30])

      docs = [
        d4h_doc(1, "Member", ctx.member.d4h_member_id, %{}),
        d4h_doc(2, "Event", chores.d4h_activity_id, %{}),
        d4h_doc(3, "Event", 123_456_789, %{}),
        d4h_doc(4, "Event", ctx.activities["event"].d4h_activity_id, %{"fileSize" => 100_000_001})
      ]

      stub_d4h(docs, %{})

      assert {:ok, %{copied: 0}} = CopyD4HFiles.call(ctx.team.id)
      assert files() == []
      assert D4HFileCopy.copied_ids(ctx.team.id) == MapSet.new()
    end

    test "copies any type: a spreadsheet, and a file listed as a PDF that isn't one", ctx do
      event = ctx.activities["event"].d4h_activity_id

      docs = [
        d4h_doc(5, "Event", event, %{
          "title" => "Roster",
          "fileExt" => "xlsx",
          "fileType" => "application/vnd.ms-excel"
        }),
        d4h_doc(6, "Event", event, %{"title" => "Notes"})
      ]

      stub_d4h(docs, %{5 => "PK\x03\x04 a spreadsheet", 6 => "plain text"})

      assert {:ok, %{copied: 2}} = CopyD4HFiles.call(ctx.team.id)

      assert [
               %{name: "Roster.xlsx", kind: :document, content_type: "application/octet-stream"},
               %{name: "Notes.pdf", kind: :other, content_type: "application/octet-stream"}
             ] = files()
    end

    test "a team with Files off, or on Records, copies nothing and asks nothing", ctx do
      off = ctx.team |> Ecto.Changeset.change(files_enabled: false) |> Repo.update!()
      records = records_team_with_user_fixture(%{files_enabled: true}).team
      stub_d4h([], %{})

      for team <- [off, records] do
        refute CopyD4HFiles.copies?(team)
        assert CopyD4HFiles.call(team.id) == {:ok, :off}
      end

      assert collect_requests() == []
    end

    test "the full refresh starts the copy after it", ctx do
      stub_d4h([d4h_doc(1, "Event", ctx.activities["event"].d4h_activity_id, %{})], %{
        1 => pdf_fixture(1)
      })

      # The refresh fetches no activities, so it deletes them; the copy runs after it.
      assert {:ok, _job} = RefreshTeamDataWorker.enqueue(ctx.team)

      assert Enum.any?(collect_requests(), fn {_method, path, query} ->
               path =~ "/documents" and query["target_resource_type"] == "Event"
             end)
    end
  end

  defp collect_requests(acc \\ []) do
    receive do
      {:d4h, method, path, query} -> collect_requests([{method, path, query} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  describe "photos an equipment batch sent (#1224)" do
    defp send_case(files_on) do
      context = %{team: team, crew: crew} = EquipmentBatchFixtures.batch_team_fixture()
      team = team |> Ecto.Changeset.change(files_enabled: files_on) |> Repo.update!()
      batch = EquipmentBatchFixtures.batch_fixture(context)
      photos = [EquipmentBatchFixtures.prepared_photo(), EquipmentBatchFixtures.prepared_photo()]
      params = %{"title" => "Radio case", "category" => "kind:1"}
      EquipmentBatchFixtures.draft_fixture(team, crew, batch, :start, params, photos: photos)
      stub = EquipmentStub.start(team)
      EquipmentBatchFixtures.send_batch(%{context | team: team}, batch)

      # The next 2 full refreshes copy the equipment again, then the files.
      d4h = D4H.build_context_from_team(team)
      for _refresh <- 1..2, do: UpsertEquipmentItems.copy(team.id, D4H.fetch_equipment(d4h))
      assert length(EquipmentStub.list(stub, "/documents")) == 2
      team
    end

    test "come back to the item once each, for every member" do
      team = send_case(true)
      assert {:ok, %{copied: 2}} = CopyD4HFiles.call(team.id)
      assert {:ok, %{copied: 0}} = CopyD4HFiles.call(team.id)

      assert [item] = EquipmentItem.get_all(team.id)
      files = RecordFile |> order_by(:d4h_document_id) |> Repo.all()

      assert Enum.map(files, & &1.name) == [
               "Radio case · Photo 1.jpeg",
               "Radio case · Photo 2.jpeg"
             ]

      assert Enum.all?(files, &(&1.equipment_item_id == item.id and not &1.admins_only))
    end

    test "stay in D4H with Files off" do
      team = send_case(false)
      assert CopyD4HFiles.call(team.id) == {:ok, :off}
      assert Repo.all(RecordFile) == []
    end
  end
end
