defmodule App.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.
  """

  import Ecto.Query, only: [select: 3]

  alias App.Model.Event
  alias App.Model.MemberCard
  alias App.Model.Team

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
  Nothing is copied unless CLOAK_KEY opens the copied access keys.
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
    opts =
      if App.Staging.on?(), do: [replace: true, skip: ["oban_jobs", "users_tokens"]], else: []

    {:ok, report} =
      repo.transact(
        fn ->
          report = App.SQLiteCopy.run(repo, path, opts)
          App.Staging.move_records_teams(repo)
          check_cloak_key(repo)
          {:ok, report}
        end,
        timeout: :infinity
      )

    report
  end

  # Cloak loads a value that another key encrypted as :error, and raises nothing.
  defp check_cloak_key(repo) do
    for {schema, field} <- [
          {Team, :d4h_access_key},
          {MemberCard, :authentication_token},
          {Event, :email_or_phone}
        ],
        value <- schema |> select([row], field(row, ^field)) |> repo.all(),
        not (is_nil(value) or is_binary(value)),
        do: raise("CLOAK_KEY doesn't open #{inspect(schema)}'s #{field}. Nothing copied.")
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
