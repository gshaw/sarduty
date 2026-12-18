defmodule App.SQLiteCopy do
  @moduledoc """
  Copies a whole SQLite database into an empty Postgres one with the same tables, for the
  move off SQLite (sarduty #109). It knows nothing of the app: the tables, columns, and
  types come from Postgres, so it copies any pair that Ecto migrated.

  - One transaction, so it all lands or nothing does. Foreign keys must be DEFERRABLE:
    they are checked at the end, so tables go in any order.
  - Nothing is guessed. A table or column Postgres lacks, a value its type can't hold, and
    a table that isn't empty each stop the copy, with where it was.
  - Every row is read back and compared with what SQLite holds, not only counted.
  - Each id sequence goes on from the highest id SQLite ever gave, not the highest still
    there, so a deleted row's id is never given again.

  Stop the app that writes to the SQLite file first. Its newest rows may still be in the
  `-wal` file beside it, so make one whole file with `VACUUM INTO 'copy.db'`, or bring both.
  SQLite reads a file that has a `-wal` only from a folder it can write to.

  Delete this, and exqlite, once the move is done.
  """

  alias Ecto.Adapters.SQL
  alias Exqlite.Sqlite3

  defmodule Error do
    @moduledoc false
    defexception [:message]
  end

  # What Ecto, Litestream, and Oban keep for themselves. Oban's jobs do move.
  @not_data ~r/\A(schema_migrations|sqlite_.*|_litestream_.*|oban_peers)\z/

  # Postgres takes 65,535 parameters in one statement.
  @max_params 65_535
  @max_rows 500
  # Files can be megabytes each.
  @max_file_rows 10

  @doc """
  Copies the SQLite file at `path` into `repo`'s database. `skip:` names SQLite tables to
  leave behind. `replace: true` empties the database first, in the same transaction, so a
  page sees the old rows or the new. `map_lists:` names the `{table, column}`s that Ecto has
  as `{:array, :map}`: SQLite's adapter wrote each map as JSON inside the list's JSON, and
  Postgres would keep those as text. Returns `%{tables: [%{name:, rows:, next_id:}],
  skipped: [name], only_in_postgres: [name]}`, or raises with nothing copied.
  """
  def run(repo, path, opts \\ []) do
    unless File.regular?(path), do: fail("No SQLite file at #{path}.")
    {:ok, db} = Sqlite3.open(path, mode: :readonly)
    # One view of the file throughout, whatever still writes to it.
    :ok = Sqlite3.execute(db, "BEGIN")

    try do
      check_file(db)

      {:ok, report} =
        repo.transact(fn -> {:ok, copy(repo, db, opts)} end, timeout: :infinity)

      report
    after
      Sqlite3.close(db)
    end
  end

  @doc "A report as lines of text: each table's rows and the next id it will give."
  def format(%{tables: tables, skipped: skipped, only_in_postgres: extra}) do
    lines =
      for %{name: name, rows: rows, next_id: next_id} <- tables do
        "#{String.pad_trailing(name, 32)}#{String.pad_leading("#{rows}", 10)}  next id #{next_id || "-"}\n"
      end

    total = tables |> Enum.map(& &1.rows) |> Enum.sum()

    extra =
      if extra == [], do: "", else: "Only in Postgres: #{Enum.join(extra, ", ")}\n"

    skipped = if skipped == [], do: "", else: "Left behind: #{Enum.join(skipped, ", ")}\n"
    total = "#{length(tables)} tables, #{total} rows, all equal\n"
    IO.iodata_to_binary([lines, total, skipped, extra])
  end

  defp check_file(db) do
    case all(db, "PRAGMA integrity_check") do
      [["ok"]] -> :ok
      problems -> fail("The SQLite file is damaged: #{problems |> List.flatten() |> hd()}")
    end
  end

  defp copy(repo, db, opts) do
    skip = Keyword.get(opts, :skip, [])
    source = source_tables(db, skip)
    target = target_tables(repo)
    tables = source |> match_tables(target) |> mark_map_lists(Keyword.get(opts, :map_lists, []))

    if opts[:replace], do: empty(repo, Map.keys(target))
    lock_empty(repo, Map.keys(tables))
    rows = copy_tables(repo, db, tables)
    next_ids = reset_sequences(repo, db, Map.keys(tables))

    copied =
      for {name, count} <- Enum.sort(rows),
          do: %{name: name, rows: count, next_id: next_ids[name]}

    %{
      tables: copied,
      skipped: skip,
      only_in_postgres: only_in_postgres(source, target) -- skip
    }
  end

  defp empty(repo, tables),
    do: repo.query!("TRUNCATE #{Enum.map_join(tables, ", ", &quoted/1)}", [], timeout: :infinity)

  defp copy_tables(repo, db, tables) do
    repo.query!("SET CONSTRAINTS ALL DEFERRED")
    rows = Map.new(tables, fn {name, columns} -> {name, copy_table(repo, db, name, columns)} end)
    # A row that points nowhere stops it here, before the rest of the work.
    repo.query!("SET CONSTRAINTS ALL IMMEDIATE", [], timeout: :infinity)
    rows
  end

  ## What to copy

  # `%{table => [column]}`
  defp source_tables(db, skip) do
    for [name] <- all(db, "SELECT name FROM sqlite_master WHERE type = 'table'"),
        name not in skip and not Regex.match?(@not_data, name),
        into: %{} do
      columns =
        for [_n, column | _rest] <- all(db, "PRAGMA table_info(#{quoted(name)})"), do: column

      {name, columns}
    end
  end

  # `%{table => [{column, type, fraction digits}]}`
  defp target_tables(repo) do
    %{rows: rows} =
      repo.query!("""
      SELECT c.table_name::text, c.column_name::text, c.udt_name::text, c.datetime_precision::int
      FROM information_schema.columns c
      JOIN information_schema.tables t USING (table_schema, table_name)
      WHERE c.table_schema = current_schema() AND t.table_type = 'BASE TABLE'
        AND c.is_generated = 'NEVER'
      ORDER BY c.table_name, c.ordinal_position
      """)

    rows
    |> Enum.reject(fn [table | _rest] -> Regex.match?(@not_data, table) end)
    |> Enum.group_by(&hd/1, fn [_table, column, type, digits] -> {column, type, digits} end)
  end

  defp match_tables(source, target) do
    missing =
      for {table, columns} <- source,
          column <- [nil | columns],
          not in_target?(target, table, column),
          do: if(column, do: "#{table}.#{column}", else: table)

    if missing != [],
      do:
        fail(
          "Postgres has no #{Enum.join(missing, ", ")}. Migrate it, or pass skip: for a table."
        )

    Map.new(source, fn {table, columns} ->
      {table, Enum.filter(target[table], fn {column, _type, _digits} -> column in columns end)}
    end)
  end

  defp mark_map_lists(tables, map_lists) do
    Map.new(tables, fn {table, columns} ->
      {table,
       Enum.map(columns, fn {column, type, digits} ->
         {column, if({table, column} in map_lists, do: "map list", else: type), digits}
       end)}
    end)
  end

  defp in_target?(target, table, nil), do: is_map_key(target, table)
  # A missing table is one problem, not one for each column.
  defp in_target?(target, table, _column) when not is_map_key(target, table), do: true
  defp in_target?(target, table, column), do: List.keymember?(target[table], column, 0)

  defp only_in_postgres(source, target) do
    extra =
      for {table, columns} <- target,
          name <- only_in_postgres(table, columns, source[table]),
          do: name

    Enum.sort(extra)
  end

  defp only_in_postgres(table, _columns, nil), do: [table]

  defp only_in_postgres(table, columns, copied),
    do: for({column, _type, _digits} <- columns, column not in copied, do: "#{table}.#{column}")

  # The lock keeps a running app from writing until this commits.
  defp lock_empty(_repo, []), do: fail("The SQLite file has no tables to copy.")

  defp lock_empty(repo, tables) do
    repo.query!(
      "LOCK TABLE #{Enum.map_join(tables, ", ", &quoted/1)} IN SHARE ROW EXCLUSIVE MODE"
    )

    full =
      Enum.filter(tables, fn table ->
        %{rows: [[any?]]} = repo.query!("SELECT EXISTS (SELECT 1 FROM #{quoted(table)})")
        any?
      end)

    if full != [],
      do: fail("Copy into an empty database. It has rows in #{Enum.join(full, ", ")}.")
  end

  ## One table

  defp copy_table(repo, db, table, columns) do
    size = rows_at_once(columns)
    names = Enum.map_join(columns, ", ", fn {column, _type, _digits} -> quoted(column) end)
    select = "SELECT #{names} FROM #{quoted(table)}"

    sent =
      db
      |> stream(select, size)
      |> Enum.reduce(%{}, fn rows, seen ->
        rows = Enum.map(rows, &convert_row(&1, table, columns))
        insert(repo, table, columns, rows)
        fingerprint(rows, seen)
      end)

    kept =
      repo
      |> SQL.stream(select, [], max_rows: size, log: false, timeout: :infinity)
      |> Enum.reduce(%{}, fn %{rows: rows}, seen -> fingerprint(rows || [], seen) end)

    compare(table, sent, kept)
    count(sent)
  end

  defp rows_at_once(columns) do
    if List.keymember?(columns, "bytea", 1),
      do: @max_file_rows,
      else: min(@max_rows, div(@max_params, length(columns)))
  end

  defp insert(_repo, _table, _columns, []), do: :ok

  defp insert(repo, table, columns, rows) do
    # One atom for each column of the app's own tables. A column the app no longer reads has
    # none yet.
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    names = Enum.map(columns, fn {column, _type, _digits} -> String.to_atom(column) end)
    repo.insert_all(table, Enum.map(rows, &Enum.zip(names, &1)), log: false, timeout: :infinity)
    :ok
  rescue
    error in [Postgrex.Error, DBConnection.EncodeError] ->
      [first | _rest] = rows

      fail(
        "#{table}, in #{length(rows)} rows from #{inspect(hd(first))}: #{Exception.message(error)}"
      )
  end

  # How many of each row there are, with its first column to name it by, whatever order
  # the two databases give them in.
  defp fingerprint(rows, seen) do
    Enum.reduce(rows, seen, fn [first | _rest] = row, seen ->
      hash =
        :crypto.hash(
          :sha256,
          row |> Enum.map(&plain/1) |> :erlang.term_to_binary([:deterministic])
        )

      Map.update(seen, hash, {1, first}, fn {count, first} -> {count + 1, first} end)
    end)
  end

  # Values that are equal but not the same term: 1.0 and 1 in JSON, and times with and
  # without a fraction.
  defp plain(%NaiveDateTime{} = time), do: {:time, NaiveDateTime.to_gregorian_seconds(time)}
  defp plain(%Time{} = time), do: {:time, Time.to_seconds_after_midnight(time)}
  defp plain(%Decimal{} = number), do: Decimal.normalize(number)
  defp plain(number) when is_float(number) and trunc(number) == number, do: trunc(number)
  defp plain(list) when is_list(list), do: Enum.map(list, &plain/1)

  defp plain(%{} = map) when not is_struct(map),
    do: Map.new(map, fn {key, value} -> {key, plain(value)} end)

  defp plain(value), do: value

  defp compare(_table, same, same), do: :ok

  defp compare(table, sent, kept) do
    differs =
      for {hash, {_count, first}} <- Map.merge(sent, kept),
          count_of(sent, hash) != count_of(kept, hash),
          uniq: true,
          do: first

    if differs != [] do
      fail(
        "#{table} differs after the copy: SQLite has #{count(sent)} rows and Postgres #{count(kept)}. " <>
          "Look at #{differs |> Enum.take(5) |> Enum.map_join(", ", &inspect/1)}."
      )
    end
  end

  defp count_of(seen, hash), do: seen |> Map.get(hash, {0, nil}) |> elem(0)
  defp count(seen), do: seen |> Map.values() |> Enum.map(&elem(&1, 0)) |> Enum.sum()

  ## Values

  defp convert_row(row, table, columns) do
    row
    |> Enum.zip(columns)
    |> Enum.map(fn {value, {column, type, digits}} ->
      case convert(value, type, digits) do
        {:ok, value} ->
          value

        :error ->
          fail(
            "#{table}.#{column} in row #{inspect(hd(row))} is not a #{type}: #{inspect(value, limit: 20, printable_limit: 80)}"
          )
      end
    end)
  end

  # A SQLite value, as Ecto's adapter wrote it, as Postgrex takes it.
  defp convert(nil, _type, _digits), do: {:ok, nil}
  defp convert(0, "bool", _digits), do: {:ok, false}
  defp convert(1, "bool", _digits), do: {:ok, true}

  defp convert(value, type, _digits) when type in ~w(int2 int4 int8) and is_integer(value),
    do: {:ok, value}

  defp convert(value, type, _digits) when type in ~w(float4 float8) and is_number(value),
    do: {:ok, value / 1}

  defp convert(value, type, _digits) when type in ~w(text varchar citext) and is_binary(value),
    do:
      if(String.valid?(value) and not String.contains?(value, <<0>>),
        do: {:ok, value},
        else: :error
      )

  defp convert(value, "bytea", _digits) when is_binary(value), do: {:ok, value}

  defp convert(value, type, digits)
       when type in ~w(timestamp timestamptz) and is_binary(value) do
    # Ecto writes UTC, with and without the Z.
    text = if value =~ ~r/(Z|[+-]\d\d:?\d\d)\z/, do: value, else: value <> "Z"

    case DateTime.from_iso8601(text) do
      {:ok, time, _offset} ->
        time = if digits == 0, do: DateTime.truncate(time, :second), else: time
        {:ok, if(type == "timestamp", do: DateTime.to_naive(time), else: time)}

      _error ->
        :error
    end
  end

  defp convert(value, "date", _digits) when is_binary(value),
    do: value |> Date.from_iso8601() |> parsed()

  defp convert(value, "time", _digits) when is_binary(value),
    do: value |> Time.from_iso8601() |> parsed()

  defp convert(value, type, _digits) when type in ~w(json jsonb) and is_binary(value),
    do: value |> Jason.decode() |> parsed()

  defp convert(value, "map list", _digits) when is_binary(value) do
    with {:ok, list} when is_list(list) <- Jason.decode(value),
         items = Enum.map(list, &convert_map/1),
         true <- Enum.all?(items, &is_map/1) do
      {:ok, items}
    else
      _error -> :error
    end
  end

  defp convert(value, "uuid", _digits) when is_binary(value),
    do: value |> Ecto.UUID.dump() |> parsed()

  defp convert(value, "numeric", _digits) when is_float(value),
    do: {:ok, Decimal.from_float(value)}

  defp convert(value, "numeric", _digits) when is_integer(value) or is_binary(value),
    do: Decimal.cast(value)

  # One of the type's names, which Postgres checks.
  defp convert(value, "oban_job_state", _digits) when is_binary(value), do: {:ok, value}

  # Ecto keeps a list as JSON.
  defp convert(value, "_jsonb", _digits) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, list} when is_list(list) -> {:ok, list}
      _error -> :error
    end
  end

  defp convert(value, "_" <> type, digits) when is_binary(value) do
    with {:ok, list} when is_list(list) <- Jason.decode(value),
         items = Enum.map(list, &convert(&1, type, digits)),
         true <- Enum.all?(items, &match?({:ok, _item}, &1)) do
      {:ok, Enum.map(items, &elem(&1, 1))}
    else
      _error -> :error
    end
  end

  defp convert(_value, _type, _digits), do: :error

  # `["{\"id\":1}"]`, or `[{"id":1}]` where SQL wrote it.
  defp convert_map(%{} = map), do: map

  defp convert_map(item) when is_binary(item) do
    case Jason.decode(item) do
      {:ok, map} -> map
      _error -> :error
    end
  end

  defp convert_map(_item), do: :error

  defp parsed({:ok, value}), do: {:ok, value}
  defp parsed(_error), do: :error

  ## Sequences

  # `%{table => next id}`
  defp reset_sequences(repo, db, tables) do
    given = given_ids(db)

    %{rows: rows} =
      repo.query!(
        """
        SELECT c.relname::text, a.attname::text, s.seqrelid::regclass::text, s.seqstart
        FROM pg_class c
        JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
        JOIN pg_sequence s
          ON s.seqrelid = pg_get_serial_sequence(quote_ident(c.relname), a.attname)::regclass
        WHERE c.relnamespace = current_schema()::regnamespace AND c.relname = ANY($1)
        """,
        [tables]
      )

    Map.new(rows, fn [table, column, sequence, start] ->
      %{rows: [[highest]]} = repo.query!("SELECT max(#{quoted(column)}) FROM #{quoted(table)}")
      next = Enum.max([start, (highest || 0) + 1, Map.get(given, table, 0) + 1])
      # Not setval, which a rollback doesn't undo. The name comes from Postgres, quoted.
      repo.query!("ALTER SEQUENCE #{sequence} RESTART WITH #{next}")
      {table, next}
    end)
  end

  # The highest id SQLite gave in each AUTOINCREMENT table, deleted rows' too.
  defp given_ids(db) do
    case all(db, "SELECT name FROM sqlite_master WHERE name = 'sqlite_sequence'") do
      [] -> %{}
      _found -> db |> all("SELECT name, seq FROM sqlite_sequence") |> Map.new(&List.to_tuple/1)
    end
  end

  ## SQLite

  defp all(db, sql), do: db |> stream(sql, @max_rows) |> Enum.concat()

  # Lists of up to `size` rows.
  defp stream(db, sql, size) do
    Stream.resource(
      fn ->
        case Sqlite3.prepare(db, sql) do
          {:ok, statement} -> statement
          {:error, reason} -> fail("SQLite: #{reason}. Is the file's folder writable?")
        end
      end,
      fn
        {:done, statement} ->
          {:halt, statement}

        statement ->
          case Sqlite3.multi_step(db, statement, size) do
            {:rows, rows} -> {[rows], statement}
            {:done, rows} -> {[rows], {:done, statement}}
            error -> fail("SQLite: #{inspect(error)}")
          end
      end,
      fn
        {:done, statement} -> Sqlite3.release(db, statement)
        statement -> Sqlite3.release(db, statement)
      end
    )
  end

  defp quoted(name), do: ~s("#{String.replace(name, ~s("), ~s(""))}")

  defp fail(message), do: raise(Error, message: message)
end
