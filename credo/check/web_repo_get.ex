defmodule Credo.Check.WebRepoGet do
  use Credo.Check,
    base_priority: :high,
    category: :warning,
    explanations: [
      check: """
      `Repo.get` and `Repo.get!` load a record by its id alone. In web code the id
      often comes from a URL or an event, so anyone on one team could name another
      team's record (#32, #43).

      Only lib/web/ is checked: workers and operations load by ids they were handed.

      Look the record up through the current team:

          # Any team's member
          Repo.get!(Member, id)

          # This team's member
          Member.find!(team, id)

      When the id doesn't come from a person, such as one a signed token names, disable
      the check on that line and say where the id comes from.
      """
    ]

  @doc false
  @impl Credo.Check
  def run(%SourceFile{filename: "lib/web/" <> _} = source_file, params) do
    ctx = Context.build(source_file, params, __MODULE__)

    {_ast, issues} =
      source_file
      |> SourceFile.ast()
      |> Macro.prewalk([], fn
        {{:., _, [{:__aliases__, _, aliases}, fun]}, meta, _args} = node, issues
        when fun in [:get, :get!] ->
          if List.last(aliases) == :Repo,
            do: {node, [issue(ctx, meta, Atom.to_string(fun)) | issues]},
            else: {node, issues}

        node, issues ->
          {node, issues}
      end)

    Enum.reverse(issues)
  end

  def run(%SourceFile{}, _params), do: []

  defp issue(ctx, meta, trigger) do
    format_issue(ctx,
      message:
        "Repo.#{trigger} loads a record by its id alone, from any team. " <>
          "Look it up through the current team, such as Member.find!(team, id).",
      trigger: trigger,
      line_no: meta[:line],
      column: meta[:column]
    )
  end
end
