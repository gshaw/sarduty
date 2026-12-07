defmodule Service.TimeBucketsTest do
  use ExUnit.Case, async: true

  alias Service.TimeBuckets

  test "shades split the busiest count into quarters" do
    assert TimeBuckets.level(0, 8) == 0
    assert TimeBuckets.level(1, 8) == 1
    assert TimeBuckets.level(4, 8) == 2
    assert TimeBuckets.level(8, 8) == 4
  end
end
