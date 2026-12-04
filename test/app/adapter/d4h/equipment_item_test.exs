defmodule App.Adapter.D4H.EquipmentItemTest do
  use ExUnit.Case, async: true

  alias App.Adapter.D4H.EquipmentItem
  alias App.Adapter.D4H.EquipmentUsage

  # Shaped like South Fraser's items in D4H, 2026-10-10.
  defp record(location) do
    %{
      "id" => 186_445,
      "ref" => "COMMAND RADIO DRAWER",
      "type" => "EQUIPMENT",
      "status" => "OPERATIONAL",
      "barcode" => "SF0579",
      "serial" => "",
      "kind" => %{"id" => 22_763, "resourceType" => "EquipmentKind"},
      "location" => location,
      "dateExpires" => "2027-03-01T00:00:00.000Z",
      "parents" => []
    }
  end

  test "an item in a D4H location takes the location's title" do
    item =
      %{"resourceType" => "EquipmentLocation", "id" => 875}
      |> record()
      |> EquipmentItem.build(%{22_763 => %{"title" => "Radio Kit"}}, %{
        875 => "South Fraser SAR Yard"
      })

    assert item.title == "COMMAND RADIO DRAWER"
    assert item.item_type == "equipment"
    assert item.status == "operational"
    assert item.kind == "Radio Kit"
    assert item.d4h_location_id == 875
    assert item.location_title == "South Fraser SAR Yard"
    assert item.d4h_container_id == nil
    assert item.serial == nil
    assert item.expires_at == ~U[2027-03-01 00:00:00Z]
  end

  test "an item takes its embedded brand and model titles" do
    item =
      %{"resourceType" => "EquipmentLocation", "id" => 875}
      |> record()
      |> Map.merge(%{
        "brand" => %{"id" => 7, "resourceType" => "EquipmentBrand", "title" => "Motorola"},
        "model" => %{"id" => 9, "resourceType" => "EquipmentModel", "title" => "APX 900"}
      })
      |> EquipmentItem.build()

    assert {item.brand, item.model} == {"Motorola", "APX 900"}
  end

  test "D4H's none, null, a missing object, or a blank title is no brand or model" do
    nones = [
      nil,
      %{"id" => nil, "resourceType" => "EquipmentModel"},
      %{"id" => 9, "resourceType" => "EquipmentModel", "title" => ""},
      %{"id" => 9, "resourceType" => "EquipmentModel", "title" => "  "}
    ]

    for none <- nones do
      item =
        %{"resourceType" => "EquipmentLocation", "id" => 875}
        |> record()
        |> Map.merge(%{"brand" => none, "model" => none})
        |> EquipmentItem.build()

      assert {item.brand, item.model} == {nil, nil}
    end

    item =
      %{"resourceType" => "EquipmentLocation", "id" => 875} |> record() |> EquipmentItem.build()

    assert {item.brand, item.model} == {nil, nil}
  end

  test "an item's blank cost is its kind's, in whole cents" do
    kinds =
      Map.new([
        EquipmentItem.build_kind(%{
          "id" => 22_763,
          "title" => "Truck",
          "costPerDistance" => 67,
          "costPerHour" => 3000,
          "costPerUse" => nil
        })
      ])

    record =
      nil
      |> record()
      |> Map.merge(%{"costPerDistance" => nil, "costPerHour" => 0, "costPerUse" => 2500})

    item = EquipmentItem.build(record, kinds)

    assert item.kind == "Truck"

    assert {item.cost_per_km_cents, item.cost_per_hour_cents, item.cost_per_use_cents} ==
             {67, 0, 2500}

    # The item embeds its kind with the kind's costs.
    embedded =
      record(nil)
      |> Map.put("kind", %{"id" => 1, "title" => "Radio", "costPerHour" => 1500})
      |> EquipmentItem.build()

    assert {embedded.kind, embedded.cost_per_hour_cents, embedded.cost_per_km_cents} ==
             {"Radio", 1500, nil}
  end

  test "D4H nests an item in another item through its location" do
    item = %{"resourceType" => "Equipment", "id" => 186_746} |> record() |> EquipmentItem.build()

    assert item.d4h_container_id == 186_746
    assert item.d4h_location_id == nil
  end

  test "an item with a member is theirs, and one with no place has none" do
    held = %{"resourceType" => "Member", "id" => 15_944} |> record() |> EquipmentItem.build()
    assert held.d4h_member_id == 15_944

    nowhere =
      %{"resourceType" => "EquipmentLocation", "id" => nil} |> record() |> EquipmentItem.build()

    assert {nowhere.d4h_location_id, nowhere.d4h_container_id, nowhere.d4h_member_id} ==
             {nil, nil, nil}
  end

  test "a usage names its activity and item, with minutes" do
    usage =
      EquipmentUsage.build(%{
        "id" => 638_650,
        "activity" => %{"id" => 369_989, "resourceType" => "Incident"},
        "equipment" => %{"id" => 377_251, "ref" => "Call-Out Rate"},
        "duration" => 60,
        "distance" => nil,
        "used" => 0
      })

    assert usage.d4h_equipment_usage_id == 638_650
    assert usage.d4h_activity_id == 369_989
    assert usage.d4h_equipment_id == 377_251
    assert usage.minutes == 60
  end

  test "a vehicle's usage comes in meters and keeps whole km" do
    usage =
      EquipmentUsage.build(%{
        "id" => 638_651,
        "activity" => %{"id" => 369_989, "resourceType" => "Incident"},
        "equipment" => %{"id" => 377_252, "ref" => "SOUTH FRASER 2"},
        "duration" => nil,
        "distance" => 244_000,
        "used" => 0
      })

    assert usage.distance == 244
  end
end
