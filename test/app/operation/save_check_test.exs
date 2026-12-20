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

  describe "contents lines" do
    @headlamp %{id: 302, title: "Headlamp 7"}
    @splint %{id: 301, title: "SAM splint 1"}

    defp contents_answers(headlamp, out? \\ false),
      do:
        answers(:ok, :ok, :ok)
        |> Map.put({:item, 302}, %{answer: headlamp, note: nil, out_of_service: out?})
        |> Map.put({:item, 301}, %{answer: :here, note: nil, out_of_service: false})

    test "come first, Missing opens a problem keyed by the item, with no row without the box" do
      form = %{
        lines: @lines,
        contents: [@headlamp, @splint],
        answers: contents_answers(:missing),
        shown: %{}
      }

      assert {:ok, %{answers: [headlamp, splint, %{heading: true} | _rest], row: nil}} =
               plan(form, [], "operational")

      assert %{text: "Headlamp 7", answer: :missing, problem: :new, contents_item_id: 302} =
               headlamp

      assert %{answer: :here, problem: nil, contents_item_id: 301} = splint
    end

    test "Missing on an item with an open problem reports it, whatever its words now" do
      form = %{
        lines: @lines,
        contents: [@headlamp, @splint],
        answers: contents_answers(:missing),
        shown: %{}
      }

      open = [%{id: 8, line_key: "missing: headlamp 7 (old name)", missing_item_id: 302}]
      assert {:ok, %{answers: [%{problem: {:open, 8}} | _rest]}} = plan(form, open)
    end

    test "Missing with the box takes the container out" do
      form = %{
        lines: @lines,
        contents: [@headlamp, @splint],
        answers: contents_answers(:missing, true),
        shown: %{}
      }

      assert {:ok, %{row: @unserviceable}} = plan(form, [], "operational")
    end

    test "read_form/4 needs Here or Missing on each, and Missing's note is optional" do
      params = %{
        "answers" => %{
          @tires => %{"answer" => "ok"},
          @lights => %{"answer" => "ok"},
          @body => %{"answer" => "ok"}
        },
        "readings" => %{"Odometer (km)" => "1"},
        "contents" => %{"302" => %{"answer" => "missing", "note" => " "}}
      }

      assert {:error, %{{:line, {:item, 301}} => "Select Here or Missing."}} =
               SaveCheck.read_form(checklist(), params, %{}, [@headlamp, @splint])

      params = put_in(params, ["contents", "301"], %{"answer" => "here"})

      assert {:ok, %{answers: %{{:item, 302} => %{answer: :missing, note: nil}}}} =
               SaveCheck.read_form(checklist(), params, %{}, [@headlamp, @splint])
    end
  end

  describe "what a contents check finds (#1224)" do
    @kit %EquipmentItem{id: 303, title: "Trauma kit 4", d4h_equipment_id: 33, barcode: nil}
    @found %EquipmentItem{id: 400, title: "Headlamp 9"}

    defp found_form(extras, labels \\ %{}) do
      answers = answers(:ok, :ok, :ok)
      here = %{answer: :here, note: nil, out_of_service: false}

      %{
        lines: @lines,
        contents: [@kit],
        answers: Map.put(answers, {:item, 303}, here),
        shown: %{},
        labels: labels,
        extras: extras,
        service: "D4H"
      }
    end

    @bag %{kind: :not_in_d4h, title: "Pump bag", barcode: "CR0612", note: "Red bag", photo: nil}

    test "a new label is a barcode row and stays on its line" do
      assert {:ok, %{answers: [kit | _rest], labels: [row], row: nil}} =
               plan(found_form([], %{303 => "CR0611"}), [])

      assert kit.label == "CR0611"

      assert row == %ChangeSetRow{
               action: :update_equipment_item,
               d4h_record_id: 33,
               old_value: %{"barcode" => nil},
               new_value: %{"barcode" => "CR0611"}
             }
    end

    test "Also here and Not in D4H follow the contents, each a new problem" do
      form = found_form([%{kind: :also_here, item: @found}, @bag, @bag])

      assert {:ok, %{answers: [_kit, also, bag, %{heading: true} | _rest], labels: []}} =
               plan(form, [])

      assert %{text: "Headlamp 9", answer: :also_here, problem: :new, contents_item_id: 400} =
               also

      assert %{
               text: "Pump bag",
               answer: :not_in_d4h,
               problem: :new,
               label: "CR0612",
               note: "Red bag",
               problem_text: "Not in D4H: Pump bag"
             } = bag
    end

    test "each reports the open problem with its key instead" do
      form = found_form([%{kind: :also_here, item: @found}, %{@bag | title: "pump BAG "}])

      open = [
        %{id: 5, found_item_id: 400, line_key: "also here: headlamp 9 (old)"},
        %{id: 6, found_title: "Pump bag", line_key: "not in d4h: pump bag"}
      ]

      assert {:ok, %{answers: [_kit, %{problem: {:open, 5}}, %{problem: {:open, 6}} | _rest]}} =
               plan(form, open)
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
