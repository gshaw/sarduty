defmodule App.Operation.SaveChecklistTest do
  use App.DataCase, async: true

  import App.DataFixtures

  alias App.Model.Checklist
  alias App.Model.EquipmentKind
  alias App.Model.EquipmentModel
  alias App.Operation.SaveChecklist

  # Shot F's checklist on issue #407.
  @lines """
  # Outside
  Tires: pressure and tread
  Lights, signals, and horn
  Body and mirrors

  # Inside
  Fuel at least 3/4
  First aid kit sealed
  Radio checks
  Wipers and washer fluid
  Seat belts
  """

  setup do
    team = team_fixture()
    truck = Repo.insert!(%EquipmentKind{team_id: team.id, d4h_kind_id: 77, title: "Truck"})
    %{team: team, truck: truck}
  end

  defp params(attrs),
    do:
      Map.merge(
        %{
          "name" => "Weekly truck check",
          "lines" => @lines,
          "readings" => "Odometer (km)",
          "covers" => "kind",
          "how_often" => "every_week",
          "who" => "everyone"
        },
        attrs
      )

  test "shot F's checklist saves 2 headings and 8 lines", %{team: team, truck: truck} do
    now = DateTime.utc_now()

    {:ok, checklist} =
      SaveChecklist.call(team, %Checklist{}, params(%{"kind_id" => "#{truck.id}"}), now)

    assert Enum.count(checklist.lines, & &1["heading"]) == 2
    assert length(Checklist.check_lines(checklist)) == 8
    assert hd(checklist.lines) == %{"heading" => true, "text" => "Outside"}
    assert checklist.readings == ["Odometer (km)"]
    assert %{covers: :kind, d4h_kind_id: 77, how_often: :every_week, everyone: true} = checklist
    assert checklist.how_often_set_at == now
  end

  test "R12's errors", %{team: team, truck: truck} do
    names = ["Weekly truck check"]
    choices = SaveChecklist.choices(team)
    base = %{"kind_id" => "#{truck.id}"}

    assert errors(params(Map.put(base, "lines", String.duplicate("a", 101))), names, choices)[
             :lines
           ] ==
             "Keep each line to 100 characters."

    assert errors(
             params(Map.put(base, "lines", "Battery voltage\nbattery voltage ")),
             names,
             choices
           )[:lines] ==
             "Each line needs its own words: “battery voltage” is there twice."

    assert errors(params(Map.put(base, "lines", "# Only a heading")), names, choices)[:lines] ==
             "Add a line to check."

    assert errors(params(Map.put(base, "name", " weekly TRUCK check")), names, choices)[:name] ==
             "Another checklist has this name."
  end

  defp errors(params, names, choices) do
    params
    |> SaveChecklist.changeset(names, choices)
    |> Map.fetch!(:errors)
    |> Map.new(fn {field, {message, _opts}} -> {field, message} end)
  end

  test "a category covers an item added later, never a lost one", %{team: team, truck: truck} do
    {:ok, checklist} =
      SaveChecklist.call(
        team,
        %Checklist{},
        params(%{"kind_id" => "#{truck.id}"}),
        DateTime.utc_now()
      )

    truck_1 = equipment_item_fixture(team, %{title: "Truck 1", d4h_kind_id: 77})

    truck_2 =
      equipment_item_fixture(team, %{title: "Truck 2", d4h_kind_id: 77, status: "unserviceable"})

    lost = equipment_item_fixture(team, %{title: "Truck 3", d4h_kind_id: 77, status: "lost"})
    equipment_item_fixture(team, %{title: "Radio 1", d4h_kind_id: 78})

    assert checklist |> Checklist.covered_items() |> Enum.map(& &1.id) == [truck_1.id, truck_2.id]
    assert Checklist.covering(lost) == []
  end

  test "a model covers by its id when two brands share its name", %{team: team} do
    philips =
      Repo.insert!(%EquipmentModel{
        team_id: team.id,
        d4h_model_id: 1,
        d4h_brand_id: 1,
        title: "HeartStart"
      })

    Repo.insert!(%EquipmentModel{
      team_id: team.id,
      d4h_model_id: 2,
      d4h_brand_id: 2,
      title: "HeartStart"
    })

    aed_1 = equipment_item_fixture(team, %{title: "AED 1", model: "HeartStart", d4h_model_id: 1})
    equipment_item_fixture(team, %{title: "AED 2", model: "HeartStart", d4h_model_id: 2})

    {:ok, checklist} =
      SaveChecklist.call(
        team,
        %Checklist{},
        params(%{"name" => "AED monthly", "covers" => "model", "model_id" => "#{philips.id}"}),
        DateTime.utc_now()
      )

    assert checklist |> Checklist.covered_items() |> Enum.map(& &1.id) == [aed_1.id]
  end

  test "items picked by name, and a change keeps when How often was set", %{team: team} do
    rope_a = equipment_item_fixture(team, %{title: "Rope kit A"})
    rope_b = equipment_item_fixture(team, %{title: "Rope kit B"})
    set_at = ~U[2026-12-01 12:00:00.000000Z]
    picked = params(%{"covers" => "items", "item_ids" => ["#{rope_a.id}", "#{rope_b.id}"]})

    {:ok, checklist} = SaveChecklist.call(team, %Checklist{}, picked, set_at)

    assert checklist |> Checklist.covered_items() |> Enum.map(& &1.title) == [
             "Rope kit A",
             "Rope kit B"
           ]

    changed = %{picked | "item_ids" => ["#{rope_b.id}"], "name" => "Rope kit after use"}
    {:ok, checklist} = SaveChecklist.call(team, checklist, changed, DateTime.utc_now())
    assert checklist |> Checklist.covered_items() |> Enum.map(& &1.title) == ["Rope kit B"]
    assert checklist.how_often_set_at == set_at

    {:ok, checklist} =
      SaveChecklist.call(
        team,
        checklist,
        %{changed | "how_often" => "every_4_weeks"},
        DateTime.utc_now()
      )

    assert DateTime.compare(checklist.how_often_set_at, set_at) == :gt
  end
end
