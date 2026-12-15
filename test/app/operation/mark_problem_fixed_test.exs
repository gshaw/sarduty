defmodule App.Operation.MarkProblemFixedTest do
  use ExUnit.Case, async: true

  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentProblem
  alias App.Operation.MarkProblemFixed

  @truck %EquipmentItem{id: 1, d4h_equipment_id: 30, title: "Truck 1"}

  @tires %EquipmentProblem{id: 1, line_text: "Tires: pressure and tread", equipment_item: @truck}
  @lights %EquipmentProblem{id: 2, line_text: "Lights, signals, and horn", equipment_item: @truck}
  @wipers %EquipmentProblem{id: 3, line_text: "Wipers and washer fluid", equipment_item: @truck}

  describe "confirm/3" do
    test "with the service In service, Mark fixed alone" do
      confirm = MarkProblemFixed.confirm(@tires, [@lights], {:ok, "operational"})

      assert confirm == %{
               question: "Mark “Tires: pressure and tread” fixed?",
               body: nil,
               choices: [],
               warning: nil,
               shown: []
             }
    end

    test "Unserviceable, it offers the return and names every other open problem" do
      confirm = MarkProblemFixed.confirm(@tires, [@lights, @wipers], {:ok, "unserviceable"})

      assert confirm.body ==
               "Truck 1 is Unserviceable. Its other open problems: “Lights, signals, and horn” and “Wipers and washer fluid”."

      assert confirm.choices == [
               {"fixed", "Mark fixed"},
               {"return", "Mark fixed and return to service"}
             ]

      assert confirm.shown == [2, 3]

      assert MarkProblemFixed.confirm(@tires, [@lights], {:ok, "unserviceable"}).body ==
               "Truck 1 is Unserviceable. Its other open problem: “Lights, signals, and horn”."

      assert MarkProblemFixed.confirm(@tires, [], {:ok, "unserviceable"}).body ==
               "Truck 1 is Unserviceable."
    end

    test "when the item can't be read, Mark fixed alone with the service's error" do
      confirm = MarkProblemFixed.confirm(@tires, [@lights], {:error, "D4H is down."})
      assert %{choices: [], warning: "D4H is down."} = confirm
    end
  end

  describe "plan/5" do
    test "Mark fixed gives no row" do
      assert MarkProblemFixed.plan(@tires, [@tires, @lights], [], :fixed, nil) == {:close, nil}
    end

    test "the return with the service still Unserviceable gives one In service row" do
      assert {:close, row} =
               MarkProblemFixed.plan(@tires, [@tires, @lights], [2], :return, "unserviceable")

      assert row == %ChangeSetRow{
               action: :update_equipment_item,
               d4h_record_id: 30,
               old_value: %{"status" => "unserviceable"},
               new_value: %{"status" => "operational"}
             }
    end

    test "the return with the service no longer Unserviceable gives no row" do
      assert MarkProblemFixed.plan(@tires, [@tires], [], :return, "operational") ==
               {:close, nil}
    end

    test "the return with a problem the confirm didn't name changes nothing" do
      assert MarkProblemFixed.plan(
               @tires,
               [@tires, @lights, @wipers],
               [2],
               :return,
               "unserviceable"
             ) ==
               {:error, :found_since}
    end

    test "a problem already closed, nothing" do
      closed = %{@tires | closed_at: ~U[2026-12-14 10:00:00Z]}

      for choice <- [:fixed, :return],
          do:
            assert(
              MarkProblemFixed.plan(closed, [], [], choice, "unserviceable") == {:error, :closed}
            )
    end
  end
end
