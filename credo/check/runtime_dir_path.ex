defmodule Credo.Check.RuntimeDirPath do
  use Credo.Check,
    base_priority: :high,
    category: :warning,
    explanations: [
      check: """
      A path built from `__DIR__` names a file in the source checkout. A release has no
      checkout, so a function that reads that path works in dev and test and fails in
      production, as CheckTypst's sample mark did (#931).

      Only lib/ is checked: tests and scripts never run in a release.

      Read the file in the module body, at compile time, with `@external_resource`, or
      build the path at run time with `Application.app_dir/2`:

          # Fails in a release
          @mark_path Path.expand("../../priv/pdf/mark.png", __DIR__)
          def mark, do: File.read!(@mark_path)

          # Works
          def mark, do: :sarduty |> Application.app_dir("priv/pdf/mark.png") |> File.read!()
      """
    ]

  @doc false
  @impl Credo.Check
  def run(%SourceFile{filename: "lib/" <> _} = source_file, params) do
    ctx = Context.build(source_file, params, __MODULE__)
    ast = SourceFile.ast(source_file)
    dir_attributes = dir_attributes(ast)

    {_ast, issues} =
      Macro.prewalk(ast, [], fn
        {op, _meta, [_head | _body]} = function, issues when op in [:def, :defp] ->
          {function, issues ++ runtime_reads(function, dir_attributes, ctx)}

        node, issues ->
          {node, issues}
      end)

    issues
  end

  def run(%SourceFile{}, _params), do: []

  # Module attributes whose value is built from __DIR__.
  defp dir_attributes(ast) do
    {_ast, names} =
      Macro.prewalk(ast, MapSet.new(), fn
        {:@, _, [{name, _, [value]}]} = node, names when is_atom(name) ->
          {node, if(dir?(value), do: MapSet.put(names, name), else: names)}

        node, names ->
          {node, names}
      end)

    names
  end

  defp dir?(ast) do
    {_ast, found?} =
      Macro.prewalk(ast, false, fn
        {:__DIR__, _, context} = node, _found? when is_atom(context) -> {node, true}
        node, found? -> {node, found?}
      end)

    found?
  end

  defp runtime_reads(function, dir_attributes, ctx) do
    {_ast, issues} =
      Macro.prewalk(function, [], fn
        {:__DIR__, meta, context} = node, issues when is_atom(context) ->
          {node, [issue(ctx, meta, "__DIR__") | issues]}

        {:@, meta, [{name, _, context}]} = node, issues when is_atom(context) ->
          if name in dir_attributes,
            do: {node, [issue(ctx, meta, "@#{name}") | issues]},
            else: {node, issues}

        node, issues ->
          {node, issues}
      end)

    Enum.reverse(issues)
  end

  defp issue(ctx, meta, trigger) do
    format_issue(ctx,
      message:
        "A function reads a path built from __DIR__, which a release doesn't have. " <>
          "Read it at compile time, or use Application.app_dir/2.",
      trigger: trigger,
      line_no: meta[:line],
      column: meta[:column]
    )
  end
end
