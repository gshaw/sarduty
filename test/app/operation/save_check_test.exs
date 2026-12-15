defmodule App.Operation.SaveCheckTest do
  use ExUnit.Case, async: true

  alias App.Model.Checklist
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

  defp checklist, do: %Checklist{lines: @lines, readings: ["Odometer (km)"]}

  defp answers(tires, lights, body),
    do: %{
      @tires => %{answer: tires, note: nil},
      @lights => %{answer: lights, note: if(lights == :problem, do: "Left signal out")},
      @body => %{answer: body, note: nil}
    }

  describe "plan/2" do
    test "shot B: Tires reports its open problem, Lights opens a new one" do
      plan = %{lines: @lines, answers: answers(:problem, :problem, :ok), shown: %{@tires => 4}}

      assert {:ok, [heading, tires, lights, body]} =
               SaveCheck.plan(plan, [%{id: 4, line_key: @tires}])

      assert %{heading: true, problem: nil} = heading
      assert %{answer: :problem, problem: {:open, 4}} = tires
      assert %{answer: :problem, problem: :new, note: "Left signal out"} = lights
      assert %{answer: :ok, problem: nil} = body
    end

    test "a problem the page showed that closed since saves nothing" do
      plan = %{lines: @lines, answers: answers(:problem, :ok, :ok), shown: %{@tires => 4}}
      assert SaveCheck.plan(plan, []) == {:error, {:closed, [@tires]}}
      assert SaveCheck.plan(plan, [%{id: 9, line_key: @tires}]) == {:error, {:closed, [@tires]}}
    end

    test "a line the page showed as new takes a problem opened since, keeping its note" do
      plan = %{lines: @lines, answers: answers(:ok, :problem, :ok), shown: %{}}

      assert {:ok, [_heading, _tires, lights, _body]} =
               SaveCheck.plan(plan, [%{id: 7, line_key: @lights}])

      assert %{problem: {:open, 7}, note: "Left signal out"} = lights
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
          @lights => %{"answer" => "problem", "note" => " Left signal out "},
          @body => %{"answer" => "skip"}
        },
        "readings" => %{"Odometer (km)" => "128,655"}
      }

      assert {:ok, %{answers: answers, readings: readings}} =
               SaveCheck.read_form(checklist(), params, %{})

      assert answers == %{
               @tires => %{answer: :ok, note: nil},
               @lights => %{answer: :problem, note: "Left signal out"},
               @body => %{answer: :skip, note: nil}
             }

      assert readings == [%{"name" => "Odometer (km)", "value" => "128655"}]
    end
  end
end
