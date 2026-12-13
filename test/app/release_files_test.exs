defmodule App.ReleaseFilesTest do
  use ExUnit.Case, async: true

  # A module that embeds a file at compile time names it with `@external_resource`. The
  # Docker build compiles only what the Dockerfile copies, from what .dockerignore lets
  # in, so a file outside lib/ and priv/ missing from either builds here and fails the
  # deploy (#138). Run-time reads of such a path are Credo.Check.RuntimeDirPath's.
  test "every embedded file outside lib/ and priv/ reaches the Docker build's mix compile" do
    paths = embedded_paths()
    assert "docs/documents.md" in paths

    copied = copied_before_compile()
    rules = ignore_rules()

    missing =
      for path <- paths,
          not String.starts_with?(path, ["lib/", "priv/"]),
          problem <- [
            if(not covered?(path, copied),
              do: "the Dockerfile doesn't COPY it before mix compile"
            ),
            if(not let_in?(path, rules), do: ".dockerignore leaves it out")
          ],
          problem != nil,
          do: "#{path}: #{problem}"

    assert missing == [], Enum.join(missing, "\n")
  end

  defp embedded_paths do
    {:ok, modules} = :application.get_key(:sarduty, :modules)
    root = File.cwd!()

    for module <- modules,
        path <- module.__info__(:attributes) |> Keyword.get_values(:external_resource),
        uniq: true,
        do: Path.relative_to(path, root)
  end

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

  # .dockerignore's rules in order; the last one a path matches decides it.
  defp ignore_rules do
    for line <- ".dockerignore" |> File.read!() |> String.split("\n"),
        line = String.trim(line),
        line != "" and not String.starts_with?(line, "#") do
      case line do
        "!" <> pattern -> {:in, String.trim(pattern, "/")}
        pattern -> {:out, String.trim(pattern, "/")}
      end
    end
  end

  defp let_in?(path, rules) do
    Enum.reduce(rules, false, fn {kind, pattern}, let_in ->
      if ignore_match?(path, pattern), do: kind == :in, else: let_in
    end)
  end

  defp ignore_match?(_path, "*"), do: true
  defp ignore_match?(path, "**/" <> name), do: Path.basename(path) == name
  defp ignore_match?(path, pattern), do: covered?(path, [pattern])

  defp covered?(path, sources),
    do: Enum.any?(sources, &(path == &1 or String.starts_with?(path, &1 <> "/")))
end
