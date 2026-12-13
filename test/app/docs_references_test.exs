defmodule App.DocsReferencesTest do
  use ExUnit.Case, async: true

  # An agent told to copy a function or read a test that isn't there searches for it, then
  # guesses (#1182, I4). Every `Module.fun/arity` and every …Test module the agent docs
  # name must exist: a function exported at that arity, a test module defined in test/.
  @docs ["AGENTS.md", "REVIEW.md" | Path.wildcard("docs/*.md")]
  @function ~r/\b((?:[A-Z][A-Za-z0-9_]*\.)+)([a-z_][a-z0-9_]*[?!]?)\/(\d+)/
  @test_module ~r/`((?:[A-Z][A-Za-z0-9_]*\.)*[A-Z][A-Za-z0-9_]*Test)`/

  test "every Module.fun/arity the docs name is exported" do
    modules = app_modules()

    missing =
      for {path, number, line} <- doc_lines(),
          [ref, module, fun, arity] <- Regex.scan(@function, line),
          not exported?(modules, String.trim_trailing(module, "."), fun, arity),
          uniq: true,
          do: "#{path}:#{number}: #{ref}"

    assert missing == [], "These don't exist at that arity:\n" <> Enum.join(missing, "\n")
  end

  test "every …Test module the docs name is defined" do
    defined = test_modules()

    missing =
      for {path, number, line} <- doc_lines(),
          [_, name] <- Regex.scan(@test_module, line),
          not library_module?(name),
          not Enum.any?(defined, &(&1 == name or String.ends_with?(&1, "." <> name))),
          uniq: true,
          do: "#{path}:#{number}: #{name}"

    assert missing == [], "No test module has this name:\n" <> Enum.join(missing, "\n")
  end

  defp doc_lines do
    for path <- @docs,
        {line, number} <- path |> File.read!() |> String.split("\n") |> Enum.with_index(1),
        do: {path, number, line}
  end

  defp app_modules do
    {:ok, modules} = :application.get_key(:sarduty, :modules)
    Enum.map(modules, &inspect/1)
  end

  # A name as the docs write it, often without its alias prefix: `Member.get_logins/2`
  # is App.Model.Member's. Any module with that name ending will do.
  defp exported?(modules, name, fun, arity) do
    arity = String.to_integer(arity)

    [name | for(module <- modules, String.ends_with?(module, "." <> name), do: module)]
    |> Enum.map(&loaded/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.any?(fn module ->
      exports = for {f, a} <- module.module_info(:exports), do: {Atom.to_string(f), a}
      {fun, arity} in exports or {"MACRO-" <> fun, arity + 1} in exports
    end)
  end

  defp library_module?(name), do: loaded(name) != nil

  defp loaded(name) do
    module = Module.safe_concat([name])
    if Code.ensure_loaded?(module), do: module
  rescue
    ArgumentError -> nil
  end

  defp test_modules do
    for path <- Path.wildcard("test/**/*_test.exs"),
        [_, name] <- Regex.scan(~r/^defmodule\s+([\w.]+)\s+do/m, File.read!(path)),
        do: name
  end
end
