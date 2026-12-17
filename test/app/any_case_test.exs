defmodule App.AnyCaseTest do
  use ExUnit.Case, async: true

  # SQLite's LIKE and NOCASE ignore case; Postgres's LIKE doesn't, and it has no NOCASE,
  # so a bare one finds fewer rows there with no error (#109). `Service.Like` has both.
  @bare ~r/NOCASE|\bI?LIKE [?'$]|(?<![\w.])i?like\(/

  # The one LIKE that says its case and escape.
  @home "lib/service/like.ex"

  test "text is matched in any case with Service.Like, never a bare LIKE or NOCASE" do
    found =
      for file <- Path.wildcard("lib/**/*.{ex,heex}"),
          file != @home,
          {line, n} <- file |> File.read!() |> String.split("\n") |> Enum.with_index(1),
          line =~ @bare,
          not (line =~ "sqlite_master"),
          do: "#{file}:#{n}: #{String.trim(line)}"

    assert found == []
  end
end
