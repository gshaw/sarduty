defmodule App.Operation.ReserveLabelsTest do
  use ExUnit.Case, async: true

  alias App.Model.EquipmentLabelRun
  alias App.Model.Team
  alias App.Operation.ReserveLabels

  @team %Team{name: "Coast Range SAR", subdomain: "coastrange"}

  describe "codes/4" do
    test "counts on from the first number, keeping the width typed" do
      assert ReserveLabels.codes("CR-", "0101", 3, MapSet.new()) == [
               "CR-0101",
               "CR-0102",
               "CR-0103"
             ]

      assert ReserveLabels.codes("CR-", "98", 3, MapSet.new()) == ["CR-98", "CR-99", "CR-100"]
    end

    test "skips a taken code, whatever its case (#1224 DW2)" do
      taken = MapSet.new(["cr-102", "cr-104"])

      assert ReserveLabels.codes("CR-", "101", 4, taken) == [
               "CR-101",
               "CR-103",
               "CR-105",
               "CR-106"
             ]
    end

    test "a sheet holds 30" do
      codes = ReserveLabels.codes("SF-", "101", ReserveLabels.per_sheet(), MapSet.new())

      assert length(codes) == 30
      assert List.last(codes) == "SF-130"
    end
  end

  describe "suggest/3" do
    test "a team's first print takes its initials and the first free number from 101" do
      form = ReserveLabels.suggest(@team, nil, MapSet.new(["cr-101", "cr-102"]))

      assert {form.prefix, form.first_number} == {"CR-", "103"}

      assert ReserveLabels.suggest(
               %Team{name: "South Fraser SAR", subdomain: "sfsar"},
               nil,
               MapSet.new()
             ).prefix ==
               "SF-"

      assert ReserveLabels.suggest(%Team{name: "WESARA", subdomain: "wesara"}, nil, MapSet.new()).prefix ==
               "WE-"
    end

    test "the next print carries on from the last, with its prefix and width" do
      last = %EquipmentLabelRun{prefix: "VAN", first_number: "0101"}
      taken = 101..130 |> Enum.map(&"van0#{&1}") |> MapSet.new()

      form = ReserveLabels.suggest(@team, last, taken)

      assert {form.prefix, form.first_number} == {"VAN", "0131"}
    end
  end
end
