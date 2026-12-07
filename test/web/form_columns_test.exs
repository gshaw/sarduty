defmodule Web.FormColumnsTest do
  @moduledoc """
  Form fields share a row only from 768px up; on a phone each takes its own line
  (/styles/forms#two-on-a-row). A bare `grid-cols-2` in a form keeps two columns on a
  phone, 140px each at 320, so labels wrap and inputs stop lining up.
  """
  use ExUnit.Case, async: true

  @root "../.." |> Path.expand(__DIR__)

  test "form rows stack on a phone" do
    found =
      for file <- @root |> Path.join("lib/web/live/**/*.ex") |> Path.wildcard(),
          source = File.read!(file),
          [row] <-
            Regex.scan(
              ~r/class="[^"]*(?<![\w:-])grid-cols-[2-9][^"]*"(?=[^>]*>\s*<\.input)/,
              source
            ),
          do: "#{Path.relative_to(file, @root)}: #{row}"

    assert found == [],
           "Use md:grid-cols-2 so fields stack on a phone (/styles/forms#two-on-a-row):\n" <>
             Enum.join(found, "\n")
  end
end
