defmodule App.Operation.RestoreTeam do
  @moduledoc """
  Puts a deleted team back from the copy of its rows App.Operation.DeleteTeam took first.
  Run by hand on the machine (docs/deployment.md); there is no page for it.

  It copies the team's rows, as DeleteTeam.scopes/2 finds them in the copy, back into
  the live database with their own ids. A sequence never goes back, so a deleted id
  is never given to a new row. Columns added since the copy take their defaults; a table
  added since has no rows to restore. Keys are checked at commit, so a row that points
  at something gone since, such as a deleted login, fails the whole restore.

  The team's files in the store, its logo with them, never left: DeleteTeam keeps them as
  long as the copy (docs/files.md).
  """

  alias App.Operation.DeleteTeam
  alias App.Repo

  @doc """
  Restores team `team_id` from the copy in `schema`. Returns `{:ok, rows}`, the rows put
  back per table, or `{:error, reason}` with nothing changed.
  """
  def call(schema, team_id) when is_binary(schema) and is_integer(team_id) do
    with :ok <- check(schema, team_id) do
      Repo.transaction(
        fn ->
          Repo.query!("SET CONSTRAINTS ALL DEFERRED")
          copy_rows(schema, team_id)
        end,
        timeout: DeleteTeam.timeout()
      )
    end
  end

  # The copy must have the team, and the live database must not: a team signed up again
  # since holds its D4H team id and subdomain.
  defp check(schema, team_id) do
    if Enum.any?(DeleteTeam.copies(), &match?({^schema, ^team_id, _taken_at}, &1)) do
      %{rows: [[d4h_team_id, subdomain]]} =
        Repo.query!(~s|SELECT d4h_team_id, subdomain FROM "#{schema}".teams WHERE id = $1|, [
          team_id
        ])

      %{rows: [[live]]} =
        Repo.query!(
          "SELECT count(*) FROM teams WHERE id = $1 OR d4h_team_id = $2 OR subdomain = $3",
          [team_id, d4h_team_id, subdomain]
        )

      if live == 0, do: :ok, else: {:error, "the team signed up again since"}
    else
      {:error, "there is no copy of team #{team_id} called #{schema}"}
    end
  end

  # Parents first, the reverse of the delete.
  defp copy_rows(schema, team_id) do
    copied = columns(schema)
    live = columns("public")

    for {table, where} <- team_id |> DeleteTeam.scopes(schema) |> Enum.reverse(),
        Map.has_key?(copied, table),
        into: %{} do
      shared = MapSet.intersection(copied[table], live[table])
      columns = Enum.map_join(shared, ", ", &~s|"#{&1}"|)

      %{num_rows: count} =
        Repo.query!(
          ~s|INSERT INTO "public"."#{table}" (#{columns}) SELECT #{columns} FROM "#{schema}"."#{table}" WHERE #{where}|
        )

      {table, count}
    end
    |> Map.reject(fn {_table, count} -> count == 0 end)
  end

  defp columns(schema) do
    %{rows: rows} =
      Repo.query!(
        "SELECT table_name, column_name FROM information_schema.columns WHERE table_schema = $1",
        [schema]
      )

    rows
    |> Enum.group_by(&hd/1, &List.last/1)
    |> Map.new(fn {table, columns} -> {table, MapSet.new(columns)} end)
  end
end
