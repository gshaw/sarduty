defmodule App.Operation.SaveCheckTest do
  use ExUnit.Case, async: true

  alias App.Model.ChangeSetRow
  alias App.Model.Checklist
  alias App.Model.EquipmentItem
  alias App.Operation.SaveCheck

  @lines [
    %{"heading" => true, "text" => "Outside"},
    %{"heading" => false, "text" => "Tires: pressure and tread"},
    %{"heading" => false, "text" => "Lights, signals, and horn"},
    %{"heading" => false, "text" => "Body and mirrors"}
  ]

  @tires "tires: pressure and tread"
  @lights "lights, signals, and horn"
  @body "body and mirrors"

  @truck %EquipmentItem{d4h_equipment_id: 30, title: "Truck 1"}

  defp checklist, do: %Checklist{lines: @lines, readings: ["Odometer (km)"]}

  defp answers(tires, lights, body, out \\ []),
    do: %{
      @tires => %{answer: tires, note: nil, out_of_service: :tires in out},
      @lights => %{
        answer: lights,
        note: if(lights == :problem, do: "Left signal out"),
        out_of_service: :lights in out
      },
      @body => %{answer: body, note: nil, out_of_service: false}
    }

  defp plan(form, open, status \\ nil), do: SaveCheck.plan(form, open, @truck, status)

  @unserviceable %ChangeSetRow{
    action: :update_equipment_item,
    d4h_record_id: 30,
    old_value: %{"status" => "operational"},
    new_value: %{"status" => "unserviceable"}
  }

  describe "plan/4" do
    test "shot B in service: one new problem and one row taking the item out" do
      form = %{
        lines: @lines,
        answers: answers(:problem, :problem, :ok, [:lights]),
        shown: %{@tires => 4}
      }

      assert {:ok, %{answers: [heading, tires, lights, body], row: row}} =
               plan(form, [%{id: 4, line_key: @tires}], "operational")

      assert %{heading: true, problem: nil} = heading
      assert %{answer: :problem, problem: {:open, 4}, out_of_service: false} = tires

      assert %{answer: :problem, problem: :new, note: "Left signal out", out_of_service: true} =
               lights

      assert %{answer: :ok, problem: nil} = body
      assert row == @unserviceable
    end

    test "with the service Unserviceable, though the copy says In service, it only asks" do
      form = %{lines: @lines, answers: answers(:ok, :problem, :ok, [:lights]), shown: %{}}
      assert {:ok, %{row: nil, answers: answers}} = plan(form, [], "unserviceable")
      assert Enum.any?(answers, &(&1.out_of_service and &1.problem == :new))
    end

    test "Problem again on an open problem that never asked, with the box, gives a row" do
      form = %{
        lines: @lines,
        answers: answers(:problem, :ok, :ok, [:tires]),
        shown: %{@tires => 4}
      }

      assert {:ok, %{answers: [_heading, tires | _rest], row: @unserviceable}} =
               plan(form, [%{id: 4, line_key: @tires}], "operational")

      assert %{problem: {:open, 4}, out_of_service: true} = tires
    end

    test "no box, no row" do
      form = %{lines: @lines, answers: answers(:ok, :problem, :ok), shown: %{}}
      assert {:ok, %{row: nil}} = plan(form, [], "operational")
      refute SaveCheck.asks_out_of_service?(form.answers)
    end

    test "a problem the page showed that closed since saves nothing" do
      form = %{lines: @lines, answers: answers(:problem, :ok, :ok), shown: %{@tires => 4}}
      assert plan(form, []) == {:error, {:closed, [@tires]}}
      assert plan(form, [%{id: 9, line_key: @tires}]) == {:error, {:closed, [@tires]}}
    end

    test "a line shown as new takes a problem opened since, keeping its note and box" do
      form = %{lines: @lines, answers: answers(:ok, :problem, :ok, [:lights]), shown: %{}}

      assert {:ok, %{answers: [_heading, _tires, lights, _body], row: @unserviceable}} =
               plan(form, [%{id: 7, line_key: @lights}], "operational")

      assert %{problem: {:open, 7}, note: "Left signal out", out_of_service: true} = lights
    end
  end

  describe "read_form/3" do
    test "every line needs an answer, a new problem a note, and each reading a number" do
      params = %{
        "answers" => %{
          @tires => %{"answer" => "problem", "note" => ""},
          @lights => %{"answer" => "problem", "note" => "  "},
          @body => %{"answer" => ""}
        },
        "readings" => %{"Odometer (km)" => "about 12"}
      }

      assert {:error, errors} = SaveCheck.read_form(checklist(), params, %{@tires => 4})

      assert errors == %{
               {:line, @lights} => "Say what's wrong.",
               {:line, @body} => "Select OK, Problem, or Skip.",
               {:reading, "Odometer (km)"} => "Enter a number, like 128655."
             }
    end

    test "reads answers and readings, dropping a note off a line not answered Problem" do
      params = %{
        "answers" => %{
          @tires => %{"answer" => "ok", "note" => "fine"},
          @lights => %{
            "answer" => "problem",
            "note" => " Left signal out ",
            "out_of_service" => "true"
          },
          @body => %{"answer" => "skip"}
        },
        "readings" => %{"Odometer (km)" => "128,655"}
      }

      assert {:ok, %{answers: answers, readings: readings}} =
               SaveCheck.read_form(checklist(), params, %{})

      assert answers == %{
               @tires => %{answer: :ok, note: nil, out_of_service: false},
               @lights => %{answer: :problem, note: "Left signal out", out_of_service: true},
               @body => %{answer: :skip, note: nil, out_of_service: false}
             }

      assert readings == [%{"name" => "Odometer (km)", "value" => "128655"}]
    end
  end
end
