defmodule App.Ops.Query do
  @moduledoc """
  Runs one SQL statement on its own read-only connection to the database, with a login
  that can only read (DATABASE_READONLY_URL), so a write fails however it's written. It
  stops at 10 s and prints at most 50 rows: aggregate in SQL.
  """

  use App.Ops.Task,
    name: "query",
    usage: "query SQL",
    summary: "Read-only SQL. Stops at 10 s, prints 50 rows. Aggregate in SQL."

  @timeout_ms 10_000
  @max_rows 50

  @impl App.Ops.Task
  def run([sql]), do: query(sql, @timeout_ms)
  def run(_args), do: {:error, "Give one SQL statement, in quotes."}

  @doc "Runs `sql` with a time limit; tests pass a short one."
  def query(sql, timeout_ms) do
    {:ok, db} = timeout_ms |> connection() |> Postgrex.start_link()

    try do
      db |> fetch(sql) |> result(timeout_ms)
    after
      GenServer.stop(db)
    end
  end

  defp connection(timeout_ms) do
    App.Repo.config()
    |> Keyword.merge(Application.get_env(:sarduty, __MODULE__, []))
    |> Keyword.take([:hostname, :port, :database, :username, :password, :ssl])
    |> Keyword.merge(
      pool_size: 1,
      backoff_type: :stop,
      max_restarts: 0,
      parameters: [
        application_name: "bin/prod query",
        default_transaction_read_only: "on",
        statement_timeout: to_string(timeout_ms)
      ]
    )
  end

  # One more row than it prints, to know there were more.
  defp fetch(db, sql) do
    Postgrex.transaction(
      db,
      fn conn ->
        with {:ok, query} <- Postgrex.prepare(conn, "", sql) do
          conn |> Postgrex.stream(query, [], max_rows: @max_rows + 1) |> Enum.take(1) |> hd()
        end
      end,
      timeout: :infinity
    )
  rescue
    error in Postgrex.Error -> {:error, error}
  end

  defp result({:ok, {:error, error}}, timeout_ms), do: result({:error, error}, timeout_ms)

  defp result({:error, %Postgrex.Error{postgres: %{code: :query_canceled}}}, timeout_ms) do
    limit = Service.Format.run_time(timeout_ms)
    {:error, "Stopped at the #{limit} limit. Aggregate in SQL, or narrow it."}
  end

  defp result({:error, %{postgres: %{message: message}}}, _timeout_ms), do: {:error, message}
  defp result({:error, error}, _timeout_ms), do: {:error, Exception.message(error)}

  defp result({:ok, %{columns: columns, rows: rows}}, _timeout_ms)
       when length(rows) > @max_rows do
    note = "Stopped at #{@max_rows} rows. Aggregate in SQL, or add a limit."
    {:ok, %{columns: columns, rows: Enum.take(rows, @max_rows), note: note}}
  end

  defp result({:ok, %{columns: columns, rows: rows}}, _timeout_ms),
    do: {:ok, %{columns: columns || [], rows: rows || []}}
end
