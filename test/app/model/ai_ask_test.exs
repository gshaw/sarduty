defmodule App.Model.AIAskTest do
  use App.DataCase, async: true

  import App.AccountsFixtures
  import App.DataFixtures

  alias App.Model.AIAsk

  @now ~U[2026-11-16 20:00:00.000000Z]

  defp ask!(owner, user, kind \\ :form),
    do:
      AIAsk.record!(
        AIAsk.owner(owner) ++
          [user_id: user.id, kind: kind, model: "m", outcome: :used, asked_at: @now]
      )

  # An organization's form asks (#1089) count toward its own daily limit, apart from its
  # teams', and Adminland names each by its owner.
  test "an organization's asks count apart from its teams', and show under its name" do
    team = team_fixture(%{name: "Valley SAR"})
    organization = organization_fixture([team], %{name: "Western SAR Association"})
    user = user_fixture()

    ask!(team, user, :report)
    ask!(organization, user)
    ask!(organization, user)
    ask!(organization, user, :history_line)

    assert AIAsk.count_today(team, @now) == 1
    assert AIAsk.count_today(organization, @now) == 2

    names = @now |> AIAsk.month_summary() |> Map.fetch!(:teams) |> Enum.map(&{&1.id, &1.name})
    assert {"team-#{team.id}", "Valley SAR"} in names
    assert {"organization-#{organization.id}", "Western SAR Association"} in names

    assert [
             "Western SAR Association",
             "Western SAR Association",
             "Western SAR Association",
             "Valley SAR"
           ] ==
             10 |> AIAsk.get_recent() |> Enum.map(&AIAsk.owner_name/1)
  end

  # The words and the tool calls can hold what a team admin typed (#1178); the numbers stay.
  test "after 90 days an ask's words and tool calls go, and its numbers stay" do
    team = team_fixture()
    user = user_fixture()

    calls = [
      %{
        "request" => 1,
        "tool" => "check_report",
        "text" => "select name from members",
        "passed" => true
      }
    ]

    old = record_with_calls!(team, user, DateTime.add(@now, -91, :day), calls)
    new = record_with_calls!(team, user, DateTime.add(@now, -89, :day), calls)

    assert AIAsk.prune_words(@now) == 1
    assert {nil, true, 5} == words_and_calls(old)
    assert {"list the members", false, 5} == words_and_calls(new)
    assert AIAsk |> where(id: ^new.id) |> select([a], a.tool_calls) |> Repo.one!() == calls
    assert AIAsk.prune_words(@now) == 0
  end

  defp record_with_calls!(team, user, asked_at, calls) do
    AIAsk.record!(
      AIAsk.owner(team) ++
        [
          user_id: user.id,
          kind: :report,
          ask: "list the members",
          model: "m",
          outcome: :used,
          turns: 5,
          tool_calls: calls,
          asked_at: asked_at
        ]
    )
  end

  defp words_and_calls(ask),
    do:
      AIAsk
      |> where(id: ^ask.id)
      |> select([a], {a.ask, is_nil(a.tool_calls), a.turns})
      |> Repo.one!()
end
