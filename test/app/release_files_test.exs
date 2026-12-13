defmodule App.ReleaseFilesTest do
  use ExUnit.Case, async: true

  # A module that embeds a file at compile time names it with `@external_resource` and a
  # path from __DIR__. The Docker build compiles only what the Dockerfile copies, from
  # what .dockerignore lets in, so a file outside lib/ and priv/ missing from either
  # builds here and fails the deploy (#138). Run-time reads of such a path are Credo's
  # Credo.Check.RuntimeDirPath.
  @dir_path ~r/Path\.expand\("([^"]+)", __DIR__\)/

  test "every embedded file outside lib/ and priv/ reaches the Docker build's mix compile" do
    paths = embedded_paths()
    assert "docs/documents.md" in paths

    copied = copied_before_compile()
    let_in = let_in()

    missing =
      for path <- paths,
          not String.starts_with?(path, ["lib/", "priv/"]),
          problem <- [
            if(not covered?(path, copied),
              do: "the Dockerfile doesn't COPY it before mix compile"
            ),
            if(not covered?(path, let_in), do: ".dockerignore leaves it out")
          ],
          problem != nil,
          do: "#{path}: #{problem}"

    assert missing == [], Enum.join(missing, "\n")
  end

  # Each path built from __DIR__ in a file that embeds one, from the project's root. A
  # glob, as Web.Components.Core's icons, is its folder.
  defp embedded_paths do
    root = File.cwd!()

    for file <- Path.wildcard("lib/**/*.ex"),
        source <- [File.read!(file)],
        source =~ "@external_resource",
        [_, relative] <- Regex.scan(@dir_path, source),
        uniq: true,
        do: relative |> Path.expand(Path.dirname(file)) |> Path.relative_to(root) |> glob_folder()
  end

  defp glob_folder(path),
    do: if(String.contains?(path, "*"), do: path |> Path.split() |> folder(), else: path)

  defp folder(parts),
    do: parts |> Enum.take_while(&(not String.contains?(&1, "*"))) |> Path.join()

  # The sources of each plain COPY above `RUN mix compile`.
  defp copied_before_compile do
    "Dockerfile"
    |> File.read!()
    |> String.split("\n")
    |> Enum.take_while(&(String.trim(&1) != "RUN mix compile"))
    |> Enum.flat_map(&copy_sources/1)
  end

  defp copy_sources(line) do
    case String.split(line) do
      ["COPY" | args] when length(args) >= 2 ->
        if Enum.any?(args, &String.starts_with?(&1, "--")), do: [], else: Enum.drop(args, -1)

      _other ->
        []
    end
  end

  # .dockerignore is an allowlist: `*`, then a `!path` for each path let in.
  defp let_in do
    for "!" <> path <- ".dockerignore" |> File.read!() |> String.split("\n"),
        do: path |> String.trim() |> String.trim("/")
  end

  defp covered?(path, sources),
    do: Enum.any?(sources, &(path == &1 or String.starts_with?(path, &1 <> "/")))
end
