defmodule App.Adapter.D4HKeysTest do
  use ExUnit.Case, async: true

  # Only adapters know D4H's JSON (AGENTS.md). Every camelCase key the D4H adapter reads
  # or writes is D4H's, so one quoted anywhere else in lib/ is a second copy of D4H's
  # shape, as lib/app/demo_cast.ex was before it moved under the adapter.
  @d4h_sources ["lib/app/adapter/d4h.ex" | Path.wildcard("lib/app/adapter/d4h/**/*.ex")]
  @key ~r/"([a-z]+[A-Z][A-Za-z0-9]*)"/

  test "D4H's camelCase keys appear only in lib/app/adapter/" do
    keys = d4h_keys()

    assert ~w(startsAt updatedAt deprecatedAddress) |> MapSet.new() |> MapSet.subset?(keys)

    hits =
      for path <- Path.wildcard("lib/**/*.{ex,heex}"),
          not String.starts_with?(path, "lib/app/adapter/"),
          {line, number} <- path |> File.read!() |> String.split("\n") |> Enum.with_index(1),
          [_, key] <- Regex.scan(@key, line),
          key in keys,
          do: "#{path}:#{number}: #{key}"

    assert hits == [],
           "Move code that knows D4H's JSON under lib/app/adapter/:\n" <> Enum.join(hits, "\n")
  end

  defp d4h_keys do
    for path <- @d4h_sources,
        [_, key] <- Regex.scan(@key, File.read!(path)),
        into: MapSet.new(),
        do: key
  end
end
