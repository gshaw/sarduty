defmodule App.Operation.CheckRefreshMissesTest do
  use ExUnit.Case, async: true

  alias App.Operation.CheckRefreshMisses

  # Earlier nights' counts as an event's data reads back: string keys.
  defp nights(n, counts), do: List.duplicate(counts, n)

  test "a table over its highest count in 30 nights is over its normal" do
    history = [%{"attendance" => 3} | nights(6, %{"attendance" => 0})]

    assert CheckRefreshMisses.over_normal(%{attendance: 4, members: 0}, history) ==
             [%{table: "attendance", count: 4, normal: 3}]
  end

  test "a night at its normal, or under, is quiet" do
    history = [%{"attendance" => 3} | nights(6, %{"attendance" => 0})]

    assert CheckRefreshMisses.over_normal(%{attendance: 3}, history) == []
    assert CheckRefreshMisses.over_normal(%{attendance: 0}, history) == []
  end

  # A few teams' refreshes rewrite thousands of attendance rows every night (2026-12-13).
  test "a team whose refresh always rewrites many rows stays quiet" do
    history = Enum.map(1_700..1_730, &%{"attendance" => &1})

    assert CheckRefreshMisses.over_normal(%{attendance: 1_725}, history) == []
    assert [%{normal: 1_730}] = CheckRefreshMisses.over_normal(%{attendance: 1_800}, history)
  end

  test "a table needs 7 nights before it has a normal" do
    assert CheckRefreshMisses.over_normal(%{tags: 50}, nights(6, %{"tags" => 0})) == []
    assert [_over] = CheckRefreshMisses.over_normal(%{tags: 50}, nights(7, %{"tags" => 0}))
  end

  test "a table counted for the first time has no normal yet" do
    history = nights(30, %{"attendance" => 0})

    assert CheckRefreshMisses.over_normal(%{attendance: 0, tags: 50}, history) == []
  end

  test "refreshes by hand count as their night, at their highest, and tonight not at all" do
    refreshes = [
      {~U[2026-12-10 06:20:00Z], %{"attendance" => 1}},
      {~U[2026-12-10 19:00:00Z], %{"attendance" => 4}},
      {~U[2026-12-11 05:50:00Z], %{"attendance" => 2, "members" => 1}},
      {~U[2026-12-11 06:10:00Z], %{"attendance" => 0}},
      {~U[2026-12-12 06:10:00Z], %{"attendance" => 9}}
    ]

    assert refreshes |> CheckRefreshMisses.nights(~U[2026-12-12 19:00:00Z]) |> Enum.sort() ==
             [%{"attendance" => 0}, %{"attendance" => 4, "members" => 1}]
  end

  test "only the 30 nights before tonight count, cut by night" do
    refreshes = [
      {~U[2026-11-12 05:00:00Z], %{"attendance" => 7}},
      {~U[2026-11-13 05:00:00Z], %{"attendance" => 3}}
    ]

    assert CheckRefreshMisses.nights(refreshes, ~U[2026-12-12 19:00:00Z]) ==
             [%{"attendance" => 3}]
  end
end
