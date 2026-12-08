defmodule App.Operation.AskAILoopTest do
  use App.DataCase, async: true

  import App.DataFixtures

  alias App.AccountsFixtures
  alias App.AI.ReportJob
  alias App.Model.AIAsk
  alias App.Operation.AskAI
  alias App.Operation.SetAISettings

  @now ~U[2026-11-24 18:00:00.000000Z]

  setup do
    admin = make_admin(AccountsFixtures.user_fixture())
    {:ok, _settings} = SetAISettings.call(%{access: "everyone", monthly_budget: "50"}, admin)
    :ok
  end

  # Two of South Fraser's asks (2026-11-24) checked a passing query until requests ran out.
  test "a Claude that keeps checking answers on the last request, which can't call a tool" do
    %{user: user, team: team} = user_with_team_fixture()
    job = stub_claude(team, "select name, standing from members")

    assert {:ok, %{query: "select name, standing from members"}} =
             AskAI.call(team, user, job, @now)

    for _n <- 1..5, do: assert_received({:claude, nil})
    assert_received {:claude, %{"type" => "none"}}
    refute_received {:claude, _choice}
  end

  test "a mistake in the last request's answer shows, with no request left to fix it" do
    %{user: user, team: team} = user_with_team_fixture()
    job = stub_claude(team, "select nope from members")

    assert {:error, {:checks, _mistake}} = AskAI.call(team, user, job, @now)
    for _n <- 1..5, do: assert_received({:claude, nil})
    assert_received {:claude, %{"type" => "none"}}
    refute_received {:claude, _choice}
  end

  # What a tool call on the ask's row may hold (#1178). Never the tool's answer: its
  # rows, a member, or a record.
  @tool_call_keys ~w(request tool text passed mistake)

  test "each request's tool calls go on the ask's row as it returns, and never an answer" do
    %{user: user, team: team} = user_with_team_fixture()
    test = self()
    bad = "select nope from members"
    good = "select name from members"

    Req.Test.stub(App.Adapter.Claude, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      request = Jason.decode!(body)
      send(test, {:recorded, recorded(team)})

      reply =
        case length(request["messages"]) do
          1 ->
            tool_uses([{"check_report", %{"query" => bad}}, {"try_report", %{"query" => good}}])

          3 ->
            tool_uses([{"check_report", %{"query" => good}}, {"draw_chart", %{"query" => good}}])

          _answer ->
            response(%{"type" => "none"}, good)
        end

      Req.Test.json(conn, reply)
    end)

    report = %{query: "select name from members", name: "Members", about: "Every member."}
    job = ReportJob.build(team, report, "list the members", @now)

    assert {:unchanged, _note, _next} = AskAI.call(team, user, job, @now)

    first = [
      %{"request" => 1, "tool" => "check_report", "text" => bad, "passed" => false},
      %{"request" => 1, "tool" => "try_report", "text" => good, "passed" => true}
    ]

    assert_received {:recorded, []}
    assert_received {:recorded, recorded} when length(recorded) == 2
    assert_received {:recorded, calls}

    assert [
             %{"request" => 1, "tool" => "check_report", "passed" => false, "mistake" => mistake},
             %{"request" => 1, "tool" => "try_report", "passed" => true},
             %{"request" => 2, "tool" => "check_report", "text" => ^good, "passed" => true},
             %{"request" => 2, "tool" => "draw_chart", "text" => nil, "passed" => false}
           ] = calls

    assert Enum.map(recorded, &Map.drop(&1, ["mistake"])) == first
    assert calls == recorded(team)
    assert mistake =~ "nope"

    for call <- calls, do: assert(Map.keys(call) -- @tool_call_keys == [])
    refute Jason.encode!(calls) =~ ~r/rows|Coast Range|made_up/
  end

  test "a tool call keeps only what it checked and whether it passed" do
    call = AskAI.tool_call(3, "try_report", "select name from members", {:ok, %{"rows" => []}})

    assert call == %{
             "request" => 3,
             "tool" => "try_report",
             "text" => "select name from members",
             "passed" => true
           }

    assert AskAI.tool_call(1, "check_report", %{"q" => 1}, {:error, "No field q."}) ==
             %{
               "request" => 1,
               "tool" => "check_report",
               "text" => nil,
               "passed" => false,
               "mistake" => "No field q."
             }
  end

  defp recorded(team),
    do: AIAsk |> where(team_id: ^team.id) |> select([a], a.tool_calls) |> Repo.one!()

  defp tool_uses(calls) do
    %{
      "stop_reason" => "tool_use",
      "content" =>
        for {name, input} <- calls do
          %{
            "type" => "tool_use",
            "id" => "c#{System.unique_integer([:positive])}",
            "name" => name,
            "input" => input
          }
        end,
      "usage" => %{"input_tokens" => 900, "output_tokens" => 100}
    }
  end

  defp stub_claude(team, answer) do
    test = self()

    Req.Test.stub(App.Adapter.Claude, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      request = Jason.decode!(body)
      send(test, {:claude, request["tool_choice"]})

      Req.Test.json(conn, response(request["tool_choice"], answer))
    end)

    report = %{query: "select name from members", name: "Members", about: "Every member."}
    ReportJob.build(team, report, "add standing", @now)
  end

  defp response(%{"type" => "none"}, answer) do
    output = %{
      "query" => answer,
      "name" => "",
      "about" => "",
      "note" => "Added standing."
    }

    %{
      "stop_reason" => "end_turn",
      "content" => [%{"type" => "text", "text" => Jason.encode!(output)}],
      "usage" => %{"input_tokens" => 900, "output_tokens" => 100}
    }
  end

  defp response(nil, _answer) do
    %{
      "stop_reason" => "tool_use",
      "content" => [
        %{
          "type" => "tool_use",
          "id" => "c#{System.unique_integer([:positive])}",
          "name" => "check_report",
          "input" => %{"query" => "select name, standing from members"}
        }
      ],
      "usage" => %{"input_tokens" => 900, "output_tokens" => 100}
    }
  end
end
