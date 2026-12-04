defmodule App.Operation.SaveEquipmentItemTest do
  use App.DataCase, async: true

  import App.DataFixtures

  alias App.Model.ChangeSetRow
  alias App.Operation.SaveEquipmentItem
  alias App.RecordsStub
  alias App.Repo
  alias App.ViewModel.EquipmentItemFormViewModel

  @tz "America/Vancouver"

  defp radio(team),
    do:
      equipment_item_fixture(team, %{
        d4h_equipment_id: 30,
        brand: "Motorola",
        model: "APX 900",
        barcode: "R1"
      })

  defp plan(item, changes, service \\ :records) do
    values = item |> EquipmentItemFormViewModel.from_item(@tz) |> Map.merge(changes)
    item |> Repo.preload(:member) |> SaveEquipmentItem.plan(values, @tz, service)
  end

  describe "plan/4 on a Records team (#1142)" do
    test "a new model sends its brand too, and a new brand its model" do
      item = radio(team_fixture())

      assert %ChangeSetRow{action: :update_equipment_item, new_value: new, old_value: old} =
               plan(item, %{model: "APX 8000"})

      assert new == %{"brand" => "Motorola", "model" => "APX 8000"}
      assert old == %{"brand" => "Motorola", "model" => "APX 900"}

      assert %ChangeSetRow{new_value: %{"brand" => "Kenwood", "model" => "APX 900"}} =
               plan(item, %{brand: "Kenwood"})
    end

    test "a barcode change sends neither, and a change of case only is no change" do
      item = radio(team_fixture())

      assert %ChangeSetRow{new_value: new} = plan(item, %{barcode: "R2"})
      assert new == %{"barcode" => "R2"}

      assert plan(item, %{brand: "motorola", model: "apx 900"}) == :unchanged
    end

    test "a D4H team's save never sends them" do
      item = radio(team_fixture())
      assert %ChangeSetRow{new_value: new} = plan(item, %{brand: "Kenwood", barcode: "R2"}, :d4h)
      assert new == %{"barcode" => "R2"}
    end
  end

  describe "call/5 on a Records team" do
    test "the applied row keeps Records' spelling of a brand typed in another case" do
      %{user: user, team: team} = records_team_with_user_fixture(%{d4h_access_key: "sdr_key"})
      item = equipment_item_fixture(team, %{d4h_equipment_id: 31, brand: "Kenwood"})

      RecordsStub.stub(
        fn "PATCH", "/equipment/31", _body ->
          {200,
           %{
             "id" => 31,
             "ref" => item.title,
             "brand" => %{"id" => 7, "resourceType" => "EquipmentBrand", "title" => "Motorola"},
             "model" => nil
           }}
        end,
        %{"/equipment-brands" => [%{"id" => 7, "title" => "Motorola"}]}
      )

      params = %{"brand" => "motorola", "model" => ""}
      assert {:ok, _item} = SaveEquipmentItem.call(team, item, params, user, DateTime.utc_now())

      assert_received {:records, "PATCH", "/equipment/31", %{"brandId" => 7, "modelId" => nil}}

      [row] = Repo.all(ChangeSetRow)
      assert row.status == :applied
      assert row.new_value == %{"brand" => "Motorola", "model" => nil}
    end
  end
end
