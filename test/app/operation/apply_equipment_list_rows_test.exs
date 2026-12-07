defmodule App.Operation.ApplyEquipmentListRowsTest do
  use App.DataCase

  import App.DataFixtures
  import Ecto.Query

  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
  alias App.Operation.ChangeEquipmentBrand
  alias App.RecordsStub
  alias App.Repo

  setup do
    %{user: user, team: team} = user_with_team_fixture(%{team: %{d4h_access_key: "d4h_key"}})

    brand = fn id, title ->
      Repo.insert!(%EquipmentBrand{team_id: team.id, d4h_brand_id: id, title: title})
    end

    model = fn id, brand_id, title ->
      Repo.insert!(%EquipmentModel{
        team_id: team.id,
        d4h_model_id: id,
        d4h_brand_id: brand_id,
        title: title
      })
    end

    %{user: user, team: team, brand: brand, model: model}
  end

  # D4H answers each write with the one brand or model it wrote.
  defp answer(_method, "/equipment-brands" <> _rest, _body), do: {200, %{"id" => 1}}
  defp answer(_method, "/equipment-models" <> _rest, _body), do: {200, %{"id" => 10}}

  defp failing_model_delete("DELETE", "/equipment-models/31", _body) do
    send(self(), {:astro_copied, Repo.get_by(EquipmentModel, d4h_model_id: 30)})
    {500, %{"title" => "Server error"}}
  end

  defp failing_model_delete("DELETE", _path, _body), do: {200, %{}}

  defp titles(query), do: query |> Repo.all() |> Enum.sort()

  defp now, do: DateTime.utc_now()

  test "a rename onto another brand's name merges, and the copy matches with no sync",
       %{user: user, team: team, brand: brand, model: model} do
    motorola = brand.(1, "Motorola")
    motorolla = brand.(2, "Motorolla")
    model.(10, 1, "APX 900")
    model.(20, 2, "APX 900")
    model.(21, 2, "XR")

    typo =
      equipment_item_fixture(team, %{
        d4h_brand_id: 2,
        brand: "Motorolla",
        d4h_model_id: 20,
        model: "APX 900",
        barcode: "R7",
        serial: "S7",
        status: "unserviceable"
      })

    RecordsStub.stub(&answer/3)

    assert {:ok, :merged, %EquipmentBrand{id: id}} =
             ChangeEquipmentBrand.rename(
               team,
               motorolla,
               %{"title" => "motorola"},
               1,
               user,
               now()
             )

    assert id == motorola.id

    assert_received {:records, "POST", "/equipment-models/merge",
                     %{"originId" => 20, "destinationId" => 10}}

    assert_received {:records, "POST", "/equipment-brands/merge",
                     %{"originId" => 2, "destinationId" => 1}}

    refute_received {:records, _method, _path, _body}

    assert titles(from b in EquipmentBrand, where: b.team_id == ^team.id, select: b.title) ==
             ["Motorola"]

    models =
      titles(
        from m in EquipmentModel,
          where: m.team_id == ^team.id,
          select: {m.d4h_model_id, m.d4h_brand_id, m.title}
      )

    assert models == [{10, 1, "APX 900"}, {21, 1, "XR"}]

    moved = Repo.get!(EquipmentItem, typo.id)

    assert {moved.d4h_brand_id, moved.brand, moved.d4h_model_id, moved.model} ==
             {1, "Motorola", 10, "APX 900"}

    assert {moved.barcode, moved.serial, moved.status, moved.title} ==
             {typo.barcode, typo.serial, typo.status, typo.title}
  end

  test "a rename to a free name is one row, and every item shows it with no sync",
       %{user: user, team: team, brand: brand} do
    motorolla = brand.(2, "Motorolla")
    item = equipment_item_fixture(team, %{d4h_brand_id: 2, brand: "Motorolla"})
    RecordsStub.stub(fn "PATCH", "/equipment-brands/2", _body -> {200, %{"id" => 2}} end)

    assert {:ok, :renamed, %EquipmentBrand{title: "Motorola"}} =
             ChangeEquipmentBrand.rename(
               team,
               motorolla,
               %{"title" => "Motorola"},
               nil,
               user,
               now()
             )

    assert_received {:records, "PATCH", "/equipment-brands/2", %{"title" => "Motorola"}}

    assert [%ChangeSetRow{action: :rename_equipment_brand, status: :applied}] =
             Repo.all(ChangeSetRow)

    assert Repo.get!(EquipmentItem, item.id).brand == "Motorola"
  end

  test "a delete stops at the write that fails, and a second try sends only the rest",
       %{user: user, team: team, brand: brand, model: model} do
    garmin = brand.(3, "Garmin")
    model.(30, 3, "Astro")
    model.(31, 3, "eTrex")

    RecordsStub.stub(&failing_model_delete/3)

    assert {:error, _text} = ChangeEquipmentBrand.delete(team, garmin, user, now())
    assert_received {:records, "DELETE", "/equipment-models/30", nil}
    assert_received {:records, "DELETE", "/equipment-models/31", nil}
    assert_received {:astro_copied, nil}
    refute_received {:records, "DELETE", "/equipment-brands/3", nil}

    assert titles(from m in EquipmentModel, where: m.team_id == ^team.id, select: m.title) ==
             ["eTrex"]

    assert EquipmentBrand.get_by_d4h_id(team, 3)

    RecordsStub.stub(fn "DELETE", _path, _body -> {200, %{}} end)
    assert :ok = ChangeEquipmentBrand.delete(team, garmin, user, now())
    refute_received {:records, "DELETE", "/equipment-models/30", nil}
    assert_received {:records, "DELETE", "/equipment-models/31", nil}
    assert_received {:records, "DELETE", "/equipment-brands/3", nil}
    assert EquipmentBrand.get_by_d4h_id(team, 3) == nil
  end

  test "a brand with an item has no delete, and sends nothing",
       %{user: user, team: team, brand: brand} do
    kenwood = brand.(4, "Kenwood")
    equipment_item_fixture(team, %{d4h_brand_id: 4, brand: "Kenwood"})

    assert ChangeEquipmentBrand.delete(team, kenwood, user, now()) ==
             {:error, "Kenwood has items. Delete only a brand with none."}

    assert Repo.all(ChangeSetRow) == []
  end
end
