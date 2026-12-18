defmodule App.Report.SQL do
  @moduledoc """
  SQL as `{iodata, params}`, joined so each `?` keeps its parameter in order. A `?` is only
  ever a parameter, and `number/1` makes them Postgres's `$1` once the query is whole.
  """

  @doc "Joins pieces, leaving out nil and false, with `separator` between them."
  def join(parts, separator \\ "") do
    {pieces, params} = parts |> Enum.filter(& &1) |> Enum.unzip()
    {Enum.intersperse(pieces, separator), Enum.concat(params)}
  end

  @doc "A piece named `name` in a select list."
  def as({sql, params}, name), do: {[sql, " AS ", name], params}

  @doc ~s(A table's name in a query: "s" for the subject, "p_member" for its parent member.)
  def table(nil), do: "\"s\""
  def table(parent), do: "\"p_#{parent}\""

  @doc "A column of a table."
  def column(table, column), do: [table, ".\"", Atom.to_string(column), "\""]

  @doc """
  A parameter's place, with the type its value has: Postgres can't tell a lone `$1`'s. A
  number is numeric, so a half compares with a whole-number column.
  """
  def mark(value) when is_number(value), do: "?::numeric"
  def mark(value) when is_boolean(value), do: "?::boolean"
  def mark(%Date{}), do: "?::date"
  def mark(%DateTime{}), do: "?::timestamp"
  def mark(_text), do: "?::text"

  @doc "An Ecto query's SQL, as a piece."
  def from_query(query, repo) do
    {sql, params} = repo.to_sql(:all, query)
    from_numbered(sql, params)
  end

  @doc "SQL already numbered, as a piece: each `$2` is a `?` with the second parameter."
  def from_numbered(sql, params) do
    sql = IO.iodata_to_binary(sql)
    values = List.to_tuple(params)

    order =
      for [n] <- Regex.scan(~r/\$(\d+)/, sql, capture: :all_but_first),
          do: elem(values, String.to_integer(n) - 1)

    {Regex.replace(~r/\$\d+/, sql, "?"), order}
  end

  @doc """
  `{sql, params}` as Postgres takes them, each `?` numbered. The same value with the same
  type is one parameter: Postgres matches what a select shows to what it groups by as
  written, and `$1` isn't `$2` even when they hold one value.
  """
  def number({sql, params}) do
    parts = Regex.split(~r/\?(::\w+)?/, IO.iodata_to_binary(sql), include_captures: true)
    {sql, {[], used}} = Enum.map_reduce(parts, {params, %{}}, &number_part/2)
    {IO.iodata_to_binary(sql), used |> Enum.sort_by(&elem(&1, 1)) |> Enum.map(&value/1)}
  end

  defp number_part("?" <> cast, {[value | rest], used}) do
    used = Map.put_new(used, {value, cast}, map_size(used) + 1)
    {["$", Integer.to_string(used[{value, cast}]), cast], {rest, used}}
  end

  defp number_part(sql, acc), do: {sql, acc}

  defp value({{value, _cast}, _n}), do: value
end
