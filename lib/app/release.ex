defmodule App.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.
  """

  import Ecto.Query, only: [select: 3]

  @app :sarduty

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  @doc """
  Copies production's SQLite database at `path` into this one (App.SQLiteCopy) and prints
  each table's rows and the time. bin/copy-production runs it. Production has to be empty.
  Staging is replaced each time, without the logins, and without the jobs still waiting,
  which production runs. Its teams are on its own Records before anything can see them.
  Nothing is copied unless the app can read every row, with a CLOAK_KEY that opens the
  copied access keys.
  """
  def copy_sqlite(path) do
    load_app()
    migrate()
    {us, {:ok, report, _apps}} = :timer.tc(fn -> with_vault(&copy_sqlite(&1, path)) end)
    report |> App.SQLiteCopy.format() |> IO.write()
    IO.write("Copied in #{Float.round(us / 1_000_000, 1)} s\n")
  end

  @doc "The copy itself, on a repo that is running."
  def copy_sqlite(repo, path) do
    staging =
      if App.Staging.on?(), do: [replace: true, skip: ["oban_jobs", "users_tokens"]], else: []

    opts = [map_lists: map_lists()] ++ staging

    {:ok, report} =
      repo.transact(
        fn ->
          report = App.SQLiteCopy.run(repo, path, opts)
          App.Staging.move_records_teams(repo)
          check_app_reads(repo)
          {:ok, report}
        end,
        timeout: :infinity
      )

    report
  end

  # Every row as the app reads it. The copy compares what it wrote with what it read, so a
  # value in the wrong shape on both sides is equal there and breaks only a page. Cloak
  # loads a value that another key encrypted as :error, and raises nothing.
  defp check_app_reads(repo) do
    for schema <- schemas() do
      schema
      |> select([row], struct(row, ^schema.__schema__(:fields)))
      |> repo.stream(max_rows: 100)
      |> Enum.each(&check_row(&1, schema))
    end
  end

  defp check_row(row, schema) do
    for field <- schema.__schema__(:fields), Map.fetch!(row, field) == :error do
      raise "CLOAK_KEY doesn't open #{inspect(schema)}'s #{field}. Nothing copied."
    end
  end

  defp map_lists do
    for schema <- schemas(),
        field <- schema.__schema__(:fields),
        schema.__schema__(:type, field) == {:array, :map},
        do: {schema.__schema__(:source), to_string(schema.__schema__(:field_source, field))}
  end

  # Oban's jobs move too, and its SQLite engine writes `errors` as Ecto does.
  defp schemas do
    for module <- [Oban.Job | Application.spec(@app, :modules)],
        Code.ensure_loaded?(module),
        function_exported?(module, :__schema__, 1),
        module.__schema__(:source) != nil,
        do: module
  end

  defp with_vault(fun) do
    {:ok, _apps} = Application.ensure_all_started(:cloak)
    {:ok, vault} = App.Vault.start_link()
    result = Ecto.Migrator.with_repo(App.Repo, fun)
    GenServer.stop(vault)
    result
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # Many platforms require SSL when connecting to the database
    Application.ensure_all_started(:ssl)
    Application.ensure_loaded(@app)
  end
end
