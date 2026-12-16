defmodule App.Operation.RefreshD4HData.UpsertEquipmentTest do
  use App.DataCase

  import App.DataFixtures

  alias App.Adapter.D4H
  alias App.Model.ChangeSet
  alias App.Model.ChangeSetRow
  alias App.Model.D4HChange
  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentKind
  alias App.Model.EquipmentModel
  alias App.Model.EquipmentPlace
  alias App.Model.EquipmentProblem
  alias App.Model.EquipmentRetiredReason
  alias App.Model.EquipmentUsage
  alias App.Model.RecordFile
  alias App.Model.TemplateItem
  alias App.Operation.RecordD4HChanges
  alias App.Operation.RefreshD4HData.Progress
  alias App.Operation.RefreshD4HData.UpsertEquipmentItems
  alias App.Operation.RefreshD4HData.UpsertEquipmentUsages
  alias App.Operation.RetireEquipmentItem
  alias App.ViewData.ChangeHistory
  alias App.ViewModel.EquipmentRetireFormViewModel

  defp page(results), do: %{"results" => results, "totalSize" => length(results)}

  defp stub(lists) do
    Req.Test.stub(D4H, fn conn ->
      list = conn.path_info |> List.last()

      case Map.fetch(lists, list) do
        {:ok, {:status, status}} -> Plug.Conn.send_resp(conn, status, "")
        {:ok, rows} -> Req.Test.json(conn, page(rows))
        :error -> Req.Test.json(conn, page([]))
      end
    end)
  end

  defp run(team) do
    d4h = D4H.build_context_from_team(team)
    progress = Progress.quiet(team.id)
    UpsertEquipmentItems.call(d4h, team, progress)
    UpsertEquipmentUsages.call(d4h, team, progress)
  end

  test "copies items with their place and usages, and drops what D4H deleted" do
    team = team_fixture(%{d4h_access_key: "team-key"})
    member = member_fixture(team)
    activity = activity_fixture(team)
    gone = equipment_item_fixture(team)
    template_fixture(team, "Old template", [{gone, 60}])

    stub(%{
      "equipment-kinds" => [
        %{"id" => 1, "title" => "Rescue Truck", "costPerDistance" => 67, "costPerHour" => 0}
      ],
      "equipment-locations" => [%{"id" => 875, "title" => "South Fraser SAR Yard"}],
      "equipment" => [
        %{
          "id" => 100,
          "ref" => "SOUTH FRASER 2",
          "type" => "VEHICLE",
          "status" => "OPERATIONAL",
          "kind" => %{"id" => 1},
          "costPerHour" => 5000,
          "location" => %{"resourceType" => "EquipmentLocation", "id" => 875}
        },
        %{
          "id" => 101,
          "ref" => "GPS 2",
          "type" => "EQUIPMENT",
          "status" => "OPERATIONAL",
          "location" => %{"resourceType" => "Member", "id" => member.d4h_member_id}
        }
      ],
      "equipment-usages" => [
        %{
          "id" => 5000,
          "activity" => %{"resourceType" => "Exercise", "id" => activity.d4h_activity_id},
          "equipment" => %{"id" => 101},
          "duration" => 120
        },
        # An activity this copy doesn't have is skipped.
        %{
          "id" => 5001,
          "activity" => %{"resourceType" => "Incident", "id" => 1},
          "equipment" => %{"id" => 100}
        }
      ]
    })

    run(team)

    truck = Repo.get_by!(EquipmentItem, team_id: team.id, d4h_equipment_id: 100)

    assert {truck.kind, truck.location_title, truck.item_type} ==
             {"Rescue Truck", "South Fraser SAR Yard", "vehicle"}

    # Its own cost per hour, and its kind's per km.
    assert {truck.cost_per_km_cents, truck.cost_per_hour_cents, truck.cost_per_use_cents} ==
             {67, 5000, nil}

    assert Repo.get_by!(EquipmentItem, team_id: team.id, d4h_equipment_id: 101).member_id ==
             member.id

    assert [usage] = Repo.all(EquipmentUsage)
    assert {usage.activity_id, usage.minutes} == {activity.id, 120}

    refute Repo.get(EquipmentItem, gone.id)
    assert Repo.all(TemplateItem) == []
  end

  test "a sync closes Missing once D4H has the item elsewhere, and Also here once it's in the container (#1224 DW2)" do
    team = team_fixture(%{d4h_access_key: "team-key"})
    drawer = equipment_item_fixture(team, %{title: "Drawer 3", d4h_equipment_id: 300})
    other = equipment_item_fixture(team, %{title: "Drawer 1", d4h_equipment_id: 400})
    in_drawer = %{d4h_container_id: 300, location_title: nil}

    gone =
      equipment_item_fixture(
        team,
        Map.merge(in_drawer, %{title: "Headlamp 7", d4h_equipment_id: 301})
      )

    still =
      equipment_item_fixture(
        team,
        Map.merge(in_drawer, %{title: "Headlamp 8", d4h_equipment_id: 302})
      )

    found =
      equipment_item_fixture(team, %{
        title: "Headlamp 9",
        d4h_equipment_id: 401,
        d4h_container_id: 400,
        location_title: nil
      })

    checklist = checklist_fixture(team, %{items: [drawer], contents: true, lines: ""})
    check = check_fixture(drawer, checklist, member_fixture(team))

    problem = fn attrs ->
      %{team_id: team.id, equipment_item_id: drawer.id, check_id: check.id, note: ""}
      |> Map.merge(attrs)
      |> then(&struct!(EquipmentProblem, &1))
      |> Repo.insert!()
    end

    moved = problem.(%{missing_item_id: gone.id, line_text: "Missing: Headlamp 7", line_key: "a"})

    stays =
      problem.(%{missing_item_id: still.id, line_text: "Missing: Headlamp 8", line_key: "b"})

    also = problem.(%{found_item_id: found.id, line_text: "Also here: Headlamp 9", line_key: "c"})

    item = fn id, title, container ->
      %{
        "id" => id,
        "ref" => title,
        "type" => "EQUIPMENT",
        "status" => "OPERATIONAL",
        "location" => %{"resourceType" => "Equipment", "id" => container}
      }
    end

    stub(%{
      "equipment" => [
        %{"id" => 300, "ref" => "Drawer 3", "type" => "EQUIPMENT", "status" => "OPERATIONAL"},
        %{"id" => 400, "ref" => "Drawer 1", "type" => "EQUIPMENT", "status" => "OPERATIONAL"},
        item.(301, "Headlamp 7", 400),
        item.(302, "Headlamp 8", 300),
        item.(401, "Headlamp 9", 300)
      ]
    })

    run(team)

    assert Repo.reload!(other).d4h_equipment_id == 400
    assert %{closed_as: :moved, closed_at: %DateTime{}} = Repo.reload!(moved)
    assert %{closed_as: :moved} = Repo.reload!(also)
    assert %{closed_at: nil} = Repo.reload!(stays)
  end

  test "a team without D4H's equipment module has none, and the refresh goes on" do
    team = team_fixture(%{d4h_access_key: "team-key"})
    stub(%{"equipment-kinds" => {:status, 403}, "equipment-usages" => {:status, 403}})

    assert {0, _progress} = run(team)
  end

  test "deletes only this team's items and usages D4H no longer has" do
    team = team_fixture()
    activity = activity_fixture(team)
    kept = equipment_item_fixture(team)
    gone = equipment_item_fixture(team)
    kept_usage = equipment_usage_fixture(activity, kept)
    gone_usage = equipment_usage_fixture(activity, kept)

    other_team = team_fixture()
    their_item = equipment_item_fixture(other_team)
    their_usage = equipment_usage_fixture(activity_fixture(other_team), their_item)

    UpsertEquipmentUsages.delete_stale(team.id, MapSet.new([kept_usage.d4h_equipment_usage_id]))
    UpsertEquipmentItems.delete_stale(team.id, MapSet.new([kept.d4h_equipment_id]))

    assert Repo.get(EquipmentItem, kept.id)
    refute Repo.get(EquipmentItem, gone.id)
    assert Repo.get(EquipmentUsage, kept_usage.id)
    refute Repo.get(EquipmentUsage, gone_usage.id)
    assert Repo.get(EquipmentItem, their_item.id)
    assert Repo.get(EquipmentUsage, their_usage.id)
  end

  # Delete item lands here too, after its sync (#1184 R46).
  test "an item D4H no longer lists takes its files, and leaves its model's" do
    team = team_fixture()
    model = Repo.insert!(%EquipmentModel{team_id: team.id, d4h_model_id: 70, title: "F-550"})
    kept = equipment_item_fixture(team, %{d4h_model_id: 70})
    gone = equipment_item_fixture(team, %{d4h_model_id: 70})
    gone_file = record_file_fixture(gone)
    kept_file = record_file_fixture(kept)
    model_file = record_file_fixture(model)

    UpsertEquipmentItems.delete_stale(team.id, MapSet.new([kept.d4h_equipment_id]))

    refute Repo.get(RecordFile, gone_file.id)
    assert gone_file |> record_file_bytes() |> Enum.all?(&(&1 == {:error, :not_found}))
    assert Repo.get(RecordFile, kept_file.id)
    assert Repo.get(RecordFile, model_file.id)
    assert model_file |> record_file_bytes() |> Enum.all?(&match?({:ok, _bytes}, &1))
  end

  test "a refresh copies brand and model to a new item and one copied before, and updates them" do
    team = team_fixture(%{d4h_access_key: "team-key"})
    copied_before = equipment_item_fixture(team, %{d4h_equipment_id: 201})

    radio = fn id, model ->
      %{
        "id" => id,
        "ref" => "RADIO #{id}",
        "type" => "EQUIPMENT",
        "status" => "OPERATIONAL",
        "brand" => %{"id" => 7, "resourceType" => "EquipmentBrand", "title" => "Motorola"},
        "model" => %{"id" => 9, "resourceType" => "EquipmentModel", "title" => model}
      }
    end

    stub(%{"equipment" => [radio.(200, "APX 900"), radio.(201, "APX 900")]})
    run(team)

    brand_and_model = fn id ->
      item = Repo.get_by!(EquipmentItem, team_id: team.id, d4h_equipment_id: id)
      {item.brand, item.model}
    end

    assert brand_and_model.(200) == {"Motorola", "APX 900"}
    assert brand_and_model.(copied_before.d4h_equipment_id) == {"Motorola", "APX 900"}

    stub(%{"equipment" => [radio.(200, "APX 8000"), radio.(201, "APX 900")]})
    run(team)

    assert brand_and_model.(200) == {"Motorola", "APX 8000"}
  end

  describe "the lists (#1149)" do
    @team_owner %{"resourceType" => "Team", "id" => 422}
    @org_owner %{"resourceType" => "Organisation", "id" => 7}

    defp lists(overrides \\ %{}) do
      Map.merge(
        %{
          "equipment-brands" => [
            %{"id" => 7, "title" => "Motorola", "owner" => @team_owner},
            %{"id" => 8, "title" => "Garmin", "owner" => @team_owner},
            %{"id" => 9, "title" => "Kenwood", "owner" => @org_owner}
          ],
          "equipment-models" => [
            %{"id" => 70, "title" => "APX 900", "brand" => %{"id" => 7}, "owner" => @team_owner},
            %{"id" => 71, "title" => "APX 6000", "brand" => %{"id" => 7}, "owner" => @org_owner}
          ],
          "equipment-kinds" => [
            %{
              "id" => 12,
              "title" => "Radio",
              "type" => "EQUIPMENT",
              "category" => %{"id" => 3, "title" => "Comms"},
              "owner" => @org_owner
            }
          ],
          "equipment-locations" => [
            %{"id" => 875, "title" => "Hall"},
            %{"id" => 876, "title" => "Truck bay"}
          ],
          "equipment-retired-reasons" => [
            %{"id" => 17, "title" => "Expired", "owner" => @team_owner},
            %{"id" => 18, "title" => "Damage beyond repair", "owner" => @team_owner}
          ],
          "equipment" => [
            %{
              "id" => 300,
              "ref" => "RADIO 1",
              "type" => "EQUIPMENT",
              "status" => "RETIRED",
              "kind" => %{"id" => 12},
              "brand" => %{"id" => 7, "title" => "Motorola"},
              "model" => %{"id" => 70, "title" => "APX 900"},
              "notes" => "Spare battery\nin the lid",
              "dateRetired" => "2026-12-03T08:00:00Z",
              "retiredReason" => %{"id" => 17, "resourceType" => "EquipmentRetiredReason"},
              "location" => %{"resourceType" => "EquipmentLocation", "id" => 875}
            }
          ]
        },
        overrides
      )
    end

    defp titles(schema, team),
      do: schema |> where(team_id: ^team.id) |> Repo.all() |> Enum.map(& &1.title) |> Enum.sort()

    test "a refresh copies every list with its D4H ids, and each item's ids, notes, and retirement" do
      team = team_fixture(%{d4h_access_key: "team-key"})
      stub(lists())
      run(team)

      assert titles(EquipmentBrand, team) == ["Garmin", "Kenwood", "Motorola"]
      assert Repo.get_by!(EquipmentBrand, team_id: team.id, d4h_brand_id: 9).organization_owned
      refute Repo.get_by!(EquipmentBrand, team_id: team.id, d4h_brand_id: 7).organization_owned

      model = Repo.get_by!(EquipmentModel, team_id: team.id, d4h_model_id: 71)
      assert {model.title, model.d4h_brand_id, model.organization_owned} == {"APX 6000", 7, true}

      kind = Repo.get_by!(EquipmentKind, team_id: team.id, d4h_kind_id: 12)

      assert {kind.title, kind.item_type, kind.d4h_category_id, kind.organization_owned} ==
               {"Radio", "equipment", 3, true}

      assert titles(EquipmentPlace, team) == ["Hall", "Truck bay"]
      assert titles(EquipmentRetiredReason, team) == ["Damage beyond repair", "Expired"]

      item = Repo.get_by!(EquipmentItem, team_id: team.id, d4h_equipment_id: 300)

      assert {item.d4h_brand_id, item.d4h_model_id, item.d4h_kind_id} == {7, 70, 12}
      assert item.notes == "Spare battery\nin the lid"
      assert item.retired_at == ~U[2026-12-03 08:00:00Z]
      assert item.d4h_retired_reason_id == 17
    end

    test "keeps a brand no item has, and deletes what the service stops listing" do
      team = team_fixture(%{d4h_access_key: "team-key"})
      other_team = team_fixture()
      Repo.insert!(%EquipmentBrand{team_id: other_team.id, d4h_brand_id: 8, title: "Garmin"})

      stub(lists())
      run(team)

      stub(
        lists(%{
          "equipment-brands" => [%{"id" => 7, "title" => "Motorola", "owner" => @team_owner}],
          "equipment-locations" => [%{"id" => 875, "title" => "The hall"}],
          "equipment-retired-reasons" => []
        })
      )

      run(team)

      assert titles(EquipmentBrand, team) == ["Motorola"]
      assert titles(EquipmentPlace, team) == ["The hall"]
      assert titles(EquipmentRetiredReason, team) == []
      assert titles(EquipmentBrand, other_team) == ["Garmin"]
    end

    test "a model the service stops listing takes its files (#1184 R46)" do
      team = team_fixture(%{d4h_access_key: "team-key"})
      stub(lists())
      run(team)
      gone = Repo.get_by!(EquipmentModel, team_id: team.id, d4h_model_id: 71)
      kept = Repo.get_by!(EquipmentModel, team_id: team.id, d4h_model_id: 70)
      gone_file = record_file_fixture(gone)
      kept_file = record_file_fixture(kept)

      stub(lists(%{"equipment-models" => [hd(lists()["equipment-models"])]}))
      run(team)

      refute Repo.get(RecordFile, gone_file.id)
      assert gone_file |> record_file_bytes() |> Enum.all?(&(&1 == {:error, :not_found}))
      assert Repo.get(RecordFile, kept_file.id)
    end

    test "a list SAR Duty Records doesn't serve yet skips the whole copy" do
      team = team_fixture(%{d4h_access_key: "team-key"})
      item = equipment_item_fixture(team)
      stub(lists(%{"equipment-retired-reasons" => {:status, 404}}))

      assert {0, _progress} = run(team)
      assert Repo.get(EquipmentItem, item.id)
      assert titles(EquipmentBrand, team) == []
    end

    test "the first copy of the new fields adds no History line" do
      synced = ~U[2026-12-07 08:00:00Z]
      team = team_fixture(%{d4h_refreshed_at: synced, d4h_synced_at: synced})

      before =
        equipment_item_fixture(team, %{
          d4h_equipment_id: 300,
          title: "RADIO 1",
          item_type: "equipment",
          status: "retired",
          kind: "Radio",
          brand: "Motorola",
          model: "APX 900",
          d4h_location_id: 875,
          location_title: "Hall"
        })

      stub(lists())
      RecordD4HChanges.recording(team, ~U[2026-12-07 09:00:00Z], fn -> run(team) end)

      assert Repo.get!(EquipmentItem, before.id).notes == "Spare battery\nin the lid"
      changes = from c in D4HChange, where: c.equipment_item_id == ^before.id
      assert Repo.all(changes) == []
    end

    defp applied!(team, row, at) do
      user = App.AccountsFixtures.user_fixture()

      %ChangeSet{rows: [row]} =
        ChangeSet.propose!(
          %ChangeSet{team_id: team.id, source: :edit, proposed_by_user_id: user.id},
          [row]
        )

      ChangeSetRow.record!(row, {:applied, row.d4h_record_id}, at)
    end

    defp item_changes(item),
      do: D4HChange |> where([c], c.equipment_item_id == ^item.id) |> Repo.all()

    defp history(team, item),
      do: team |> ChangeHistory.for_equipment_item(item) |> Enum.map(& &1.text)

    test "a retire and the sync after it make one History line, and so does a return" do
      synced = ~U[2026-12-07 08:00:00Z]
      team = team_fixture(%{d4h_refreshed_at: synced, d4h_synced_at: synced})

      item =
        equipment_item_fixture(team, %{
          d4h_equipment_id: 300,
          title: "RADIO 1",
          status: "operational",
          notes: "Spare battery\nin the lid",
          d4h_location_id: 875,
          location_title: "Hall"
        })

      values = %EquipmentRetireFormViewModel{retired_on: ~D[2026-12-03], note: "Cracked case"}
      reason = %EquipmentRetiredReason{d4h_retired_reason_id: 17, title: "Expired"}
      row = RetireEquipmentItem.plan(item, values, reason, team.timezone)
      applied!(team, row, ~U[2026-12-07 08:30:00.000000Z])

      at_team = %{"resourceType" => "Team", "id" => 422}
      retired = lists()["equipment"] |> hd() |> Map.put("location", at_team)
      stub(lists(%{"equipment" => [retired]}))
      RecordD4HChanges.recording(team, ~U[2026-12-07 09:00:00Z], fn -> run(team) end)

      retired = Repo.get!(EquipmentItem, item.id)
      assert {retired.status, retired.d4h_location_id} == {"retired", nil}
      assert item_changes(item) == []

      assert history(team, retired) == [
               "Retired on Dec 3, 2026. Reason: Expired. Note: Cracked case"
             ]

      applied!(team, RetireEquipmentItem.return_plan(retired), ~U[2026-12-07 09:30:00.000000Z])
      team = %{team | d4h_synced_at: ~U[2026-12-07 09:00:00Z]}

      returned =
        lists()["equipment"]
        |> hd()
        |> Map.merge(%{
          "status" => "OPERATIONAL",
          "dateRetired" => nil,
          "retiredReason" => nil,
          "location" => at_team
        })

      stub(lists(%{"equipment" => [returned]}))
      RecordD4HChanges.recording(team, ~U[2026-12-07 10:00:00Z], fn -> run(team) end)

      back = Repo.get!(EquipmentItem, item.id)

      assert {back.status, back.retired_at, back.d4h_retired_reason_id} ==
               {"operational", nil, nil}

      assert item_changes(item) == []
      assert hd(history(team, back)) == "Returned to service"
      assert length(history(team, back)) == 2
    end
  end
end
