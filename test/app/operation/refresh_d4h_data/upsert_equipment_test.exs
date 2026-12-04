defmodule App.Operation.RefreshD4HData.UpsertEquipmentTest do
  use App.DataCase

  import App.DataFixtures

  alias App.Adapter.D4H
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentUsage
  alias App.Model.TemplateItem
  alias App.Operation.RefreshD4HData.Progress
  alias App.Operation.RefreshD4HData.UpsertEquipmentItems
  alias App.Operation.RefreshD4HData.UpsertEquipmentUsages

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
end
