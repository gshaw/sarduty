defmodule Service.Spans do
  @moduledoc """
  Arithmetic on stretches of time. A span is `{from, to}` in whole seconds, and holds
  `from` but not `to`, so two that touch are one stretch. Every function takes lists in any
  order, overlapping or not, and returns spans in order that neither touch nor overlap.
  """

  @doc "The span of anything with `starts_at` and `ends_at`."
  def span(%{starts_at: starts_at, ends_at: ends_at}),
    do: {DateTime.to_unix(starts_at), DateTime.to_unix(ends_at)}

  @doc "A span as `{starts_at, ends_at}` in UTC."
  def times({from, to}), do: {DateTime.from_unix!(from), DateTime.from_unix!(to)}

  @doc "The spans joined where they touch or overlap, without any that has no length."
  def union(spans) do
    spans
    |> Enum.filter(fn {from, to} -> from < to end)
    |> Enum.sort()
    |> Enum.reduce([], &join/2)
    |> Enum.reverse()
  end

  defp join({from, to}, [{last_from, last_to} | rest]) when from <= last_to,
    do: [{last_from, max(last_to, to)} | rest]

  defp join(span, joined), do: [span | joined]

  @doc "What both hold."
  def intersect(a, b), do: subtract(a, subtract(a, b))

  @doc "What `a` holds and `b` does not."
  def subtract(a, b), do: a |> union() |> cut(union(b), [])

  defp cut([], _b, kept), do: Enum.reverse(kept)
  defp cut(spans, [], kept), do: Enum.reverse(kept, spans)

  defp cut([{from, _to} | _rest] = spans, [{_from_b, to_b} | rest_b], kept) when to_b <= from,
    do: cut(spans, rest_b, kept)

  defp cut([{_from, to} = span | rest], [{from_b, _to_b} | _rest_b] = b, kept) when to <= from_b,
    do: cut(rest, b, [span | kept])

  defp cut([{from, to} | rest], [{from_b, _to_b} | _rest_b] = b, kept) when from < from_b,
    do: cut([{from_b, to} | rest], b, [{from, from_b} | kept])

  defp cut([{_from, to} | rest], [{_from_b, to_b} | _rest_b] = b, kept) when to <= to_b,
    do: cut(rest, b, kept)

  defp cut([{_from, to} | rest], [{_from_b, to_b} | rest_b], kept),
    do: cut([{to_b, to} | rest], rest_b, kept)

  @doc "What is left of the spans from `at` on."
  def from(spans, at), do: union(for {from, to} <- spans, do: {max(from, at), to})

  @doc "Whether the two share any time."
  def overlap?(a, b), do: intersect(a, b) != []

  @doc "Whether the two share any time, or one starts just as the other ends."
  def touch?(a, b), do: overlap?(longer(a), longer(b))

  defp longer(spans), do: for({from, to} <- spans, do: {from, to + 1})
end
