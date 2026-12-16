defmodule App.Model.EquipmentItemTest do
  use App.DataCase, async: true

  import App.DataFixtures

  alias App.Model.EquipmentItem

  describe "find_by_code/2" do
    setup do
      %{team: team} = user_with_team_fixture()
      %{team: team}
    end

    test "matches a barcode ignoring case and spaces, before a serial", %{team: team} do
      by_serial = equipment_item_fixture(team, %{serial: "manta 01"})
      by_barcode = equipment_item_fixture(team, %{barcode: "Manta 01 "})

      assert EquipmentItem.find_by_code(team.id, " MANTA 01").id == by_barcode.id
      Repo.delete!(by_barcode)
      assert EquipmentItem.find_by_code(team.id, "Manta 01").id == by_serial.id
    end

    test "matches a 12-digit UPC from the reader's 13-digit EAN", %{team: team} do
      item = equipment_item_fixture(team, %{barcode: "012345678905"})

      assert EquipmentItem.find_by_code(team.id, "0012345678905").id == item.id
      assert EquipmentItem.find_by_code(team.id, "012345678905").id == item.id
    end

    test "finds nothing for a blank code, a part of one, or another team's", %{team: team} do
      equipment_item_fixture(team, %{barcode: "SF0119"})
      %{team: other} = user_with_team_fixture()

      assert EquipmentItem.find_by_code(team.id, "  ") == nil
      assert EquipmentItem.find_by_code(team.id, "SF01") == nil
      assert EquipmentItem.find_by_code(other.id, "SF0119") == nil
    end

    test "a barcode match comes before a serial one on an item with no barcode", %{team: team} do
      equipment_item_fixture(team, %{barcode: nil, serial: "77A"})
      by_barcode = equipment_item_fixture(team, %{barcode: "77a"})

      assert EquipmentItem.find_by_code(team.id, "77A").id == by_barcode.id
    end

    test "prefers a usable item to a retired one with the same barcode", %{team: team} do
      equipment_item_fixture(team, %{barcode: "65#01", status: "retired"})
      current = equipment_item_fixture(team, %{barcode: "65#01"})

      assert EquipmentItem.find_by_code(team.id, "65#01").id == current.id
    end
  end

  test "search/3 finds a title, barcode, or serial in any case, and % widens it" do
    team = team_fixture()
    rope = equipment_item_fixture(team, %{title: "Static ROPE"})
    barcode = equipment_item_fixture(team, %{title: "Bag", barcode: "Rope-1"})
    serial = equipment_item_fixture(team, %{title: "Bin", serial: "x\\rope"})
    equipment_item_fixture(team, %{title: "Radio"})

    found = fn text -> team.id |> EquipmentItem.search(text) |> Enum.map(& &1.id) end

    assert found.("rOpE") == [barcode.id, serial.id, rope.id]
    assert found.("STATIC%rope") == [rope.id]
    assert found.("X\\") == [serial.id]
  end

  describe "claim_code/3 (#1224 DW3)" do
    setup do
      %{team: team} = user_with_team_fixture()
      %{team: team}
    end

    test "refuses a code another of the team's items has, of any status, ignoring case and spaces",
         %{team: team} do
      lost =
        equipment_item_fixture(team, %{title: "Radio 4", barcode: " cr-0101", status: "lost"})

      retired = equipment_item_fixture(team, %{barcode: "1042", status: "retired"})

      assert {:taken, holder} = EquipmentItem.claim_code(team.id, "CR-0101 ")
      assert holder.id == lost.id
      assert EquipmentItem.code_taken_text(holder) == "Radio 4 has this barcode."
      assert {:taken, %{id: id}} = EquipmentItem.claim_code(team.id, "1042")
      assert id == retired.id
    end

    test "allows a free code, a reserved one, the item's own, and a blank one", %{team: team} do
      item = equipment_item_fixture(team, %{barcode: "CR-0101"})
      %{team: other} = user_with_team_fixture()
      equipment_item_fixture(other, %{barcode: "CR-0102"})

      assert EquipmentItem.claim_code(team.id, "CR-0102") == :ok
      assert EquipmentItem.claim_code(team.id, "cr-0101", item) == :ok
      assert EquipmentItem.claim_code(team.id, "  ") == :ok
      assert EquipmentItem.claim_code(team.id, nil) == :ok
    end

    test "a plain number is a code like any other", %{team: team} do
      equipment_item_fixture(team, %{barcode: "1042"})

      assert {:taken, _holder} = EquipmentItem.claim_code(team.id, "1042")
      assert EquipmentItem.claim_code(team.id, "01042") == :ok
    end
  end

  test "inside/2 finds the items inside at any depth, and stops on a loop (#1149)" do
    chain = for id <- 1..12, do: %EquipmentItem{d4h_equipment_id: id, d4h_container_id: id - 1}
    [top | _rest] = chain

    assert chain |> EquipmentItem.inside(top) |> Enum.map(& &1.d4h_equipment_id) ==
             Enum.to_list(2..12)

    loop = [
      %EquipmentItem{d4h_equipment_id: 1, d4h_container_id: 2},
      %EquipmentItem{d4h_equipment_id: 2, d4h_container_id: 1}
    ]

    assert loop |> EquipmentItem.inside(hd(loop)) |> Enum.map(& &1.d4h_equipment_id) == [2]
  end

  # One word on every page (#1014): the glossary's "in service", never D4H's operational.
  test "status_label/1 names D4H's statuses as people read them" do
    assert EquipmentItem.status_label("operational") == "In service"
    assert EquipmentItem.status_label("unserviceable") == "Unserviceable"
    assert EquipmentItem.status_label("retired") == "Retired"
    assert EquipmentItem.status_label("out_for_repair") == "Out for repair"
  end
end
