defmodule Service.TimeBuckets do
  @moduledoc "Shades for the charts that colour a count: the calendar and the week."

  @doc """
  Which of 5 shades a count gets, 0 for none to 4 for the busiest. Shades split `max` into
  quarters, so 1 always shows as at least shade 1.
  """
  def level(0, _max), do: 0
  def level(_count, max) when max <= 0, do: 0
  def level(count, max), do: min(4, ceil(count * 4 / max))
end
