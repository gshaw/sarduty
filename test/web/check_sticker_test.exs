defmodule Web.CheckStickerTest do
  use ExUnit.Case, async: true

  alias App.Model.Checklist
  alias App.Model.EquipmentItem
  alias App.Model.Team
  alias Web.CheckSticker

  @team %Team{id: 1, name: "Coast Range SAR", subdomain: "coastrange"}
  @pfd_check %Checklist{id: 5, name: "PFD check"}
  @pfd1 %EquipmentItem{id: 11, title: "PFD 1"}
  @pfd2 %EquipmentItem{id: 12, title: "PFD 2"}

  defp scan(code, found, covered?, listed \\ [11]) do
    id = CheckSticker.item_id(code, @team)
    item = Enum.find([found], &(&1 && &1.id == id))
    CheckSticker.scan(@team, @pfd_check, item, covered?, listed)
  end

  test "a sticker's link reads back as its item's id" do
    assert @team |> CheckSticker.url(@pfd2) |> CheckSticker.item_id(@team) == 12
  end

  test "PFD 2's sticker, on a checklist covering it, adds it" do
    assert scan(CheckSticker.url(@team, @pfd2), @pfd2, true) == {:add, "Added PFD 2."}
  end

  test "the same sticker again, or the page's own item's, does nothing" do
    assert scan(CheckSticker.url(@team, @pfd2), @pfd2, true, [11, 12]) == :nothing
    assert scan(CheckSticker.url(@team, @pfd1), @pfd1, true) == :nothing
  end

  test "an item the checklist doesn't cover, such as Throw bag or a retired PFD, is left out" do
    throw_bag = %EquipmentItem{id: 13, title: "Throw bag"}

    assert scan(CheckSticker.url(@team, throw_bag), throw_bag, false) ==
             {:error, "Throw bag isn't on PFD check."}

    retired = %EquipmentItem{id: 14, title: "PFD 4", status: "retired"}

    assert scan(CheckSticker.url(@team, retired), retired, false) ==
             {:error, "PFD 4 isn't on PFD check."}
  end

  test "another team's sticker, an item not on this team, and plain text aren't stickers" do
    other = %Team{id: 2, name: "Silver Basin SAR", subdomain: "silverbasin"}
    not_ours = {:error, "That isn't a Coast Range SAR sticker."}

    assert scan(CheckSticker.url(other, @pfd2), @pfd2, true) == not_ours
    assert scan(CheckSticker.url(@team, %EquipmentItem{id: 99}), nil, false) == not_ours
    assert scan("PFD 2", @pfd2, true) == not_ours

    assert scan("https://sarduty.com/teams/coastrange/equipment/abc/checks/new", nil, false) ==
             not_ours

    assert scan("/teams/coastrange/equipment/12/checks/new/extra", @pfd2, true) == not_ours
  end

  test "the address on any host reads the same" do
    for host <- ["https://sarduty.com", "http://localhost:4000", "https://sd.dev.gshaw.ca", ""] do
      assert CheckSticker.item_id(host <> "/teams/coastrange/equipment/12/checks/new", @team) ==
               12
    end
  end
end
