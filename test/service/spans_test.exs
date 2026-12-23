defmodule Service.SpansTest do
  use ExUnit.Case, async: true

  alias Service.Spans

  test "joins what touches or overlaps, and drops what has no length" do
    assert Spans.union([{5, 7}, {1, 3}, {3, 4}, {6, 9}, {20, 20}]) == [{1, 4}, {5, 9}]
    assert Spans.union([{1, 10}, {2, 3}]) == [{1, 10}]
    assert Spans.union([]) == []
  end

  test "keeps what one holds and the other does not" do
    assert Spans.subtract([{1, 10}], [{3, 5}, {8, 12}]) == [{1, 3}, {5, 8}]
    assert Spans.subtract([{1, 10}, {20, 30}], [{0, 40}]) == []
    assert Spans.subtract([{1, 10}], [{10, 12}]) == [{1, 10}]
    assert Spans.subtract([{1, 5}, {6, 9}], [{4, 7}]) == [{1, 4}, {7, 9}]
    assert Spans.subtract([{1, 5}], []) == [{1, 5}]
    assert Spans.subtract([], [{1, 5}]) == []
  end

  test "keeps what both hold" do
    assert Spans.intersect([{1, 5}, {8, 12}], [{4, 9}]) == [{4, 5}, {8, 9}]
    assert Spans.intersect([{1, 5}], [{5, 9}]) == []
  end

  test "starts at a moment" do
    assert Spans.from([{1, 5}, {6, 9}], 7) == [{7, 9}]
    assert Spans.from([{1, 5}], 5) == []
  end

  test "touching is not overlapping" do
    assert Spans.touch?([{1, 5}], [{5, 9}])
    refute Spans.overlap?([{1, 5}], [{5, 9}])
    assert Spans.overlap?([{1, 6}], [{5, 9}])
    refute Spans.touch?([{1, 4}], [{5, 9}])
  end

  test "a time and its span" do
    time = %{starts_at: ~U[2027-01-02 16:00:00Z], ends_at: ~U[2027-01-03 02:00:00Z]}
    assert time |> Spans.span() |> Spans.times() == {time.starts_at, time.ends_at}
  end
end
