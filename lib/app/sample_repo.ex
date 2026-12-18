defmodule App.SampleRepo do
  @moduledoc """
  Coast Range SAR's own database (#816): the made-up team an agent's report runs on
  (`App.Report.run_sample/3`), never a real team's rows, with Silver Basin SAR beside it
  in their organization, WESARA (#963). Same migrations as App.Repo, in a database of its
  own, rebuilt from `App.CoastRange` at boot and again every night
  (App.Worker.ReseedSampleWorker), so "last 30 days" always has rows. See
  docs/reports.md, Coast Range SAR.
  """

  use Ecto.Repo,
    otp_app: :sarduty,
    adapter: Ecto.Adapters.Postgres

  import Ecto.Query, only: [from: 2]

  alias App.CoastRange
  alias App.Model.Team
  alias App.Operation.SeedCoastRange
  alias App.SilverBasin

  require Logger

  @doc """
  The date Coast Range SAR is seeded and a sample report runs as of: now, or the fixed
  date config/test.exs sets, so a saved fuzz failure replays on the same rows.
  """
  def now, do: Application.get_env(:sarduty, :sample_now) || DateTime.utc_now()

  @doc """
  Before the supervisor, as App.Release.migrate/0 is: migrates the database and seeds it. A
  failure is logged, never raised: the site runs without Coast Range SAR, and run_sample/3 says so.
  """
  def prepare(now \\ now()) do
    {:ok, {:ok, _rows}, _} = Ecto.Migrator.with_repo(__MODULE__, &prepare(&1, now), pool_size: 2)
    :ok
  rescue
    error ->
      Logger.error("Coast Range SAR was not seeded: " <> Exception.message(error))
      :error
  end

  # App.Release.migrate/0 may have just compiled the same migrations, and compiling one
  # again warns that its module is redefined.
  defp prepare(repo, now) do
    conflicts? = Code.get_compiler_option(:ignore_module_conflict)
    Code.put_compiler_option(:ignore_module_conflict, true)

    try do
      path = Ecto.Migrator.migrations_path(App.Repo)
      Ecto.Migrator.run(repo, path, :up, all: true, log: false)
    after
      Code.put_compiler_option(:ignore_module_conflict, conflicts?)
    end

    reseed!(now)
  end

  @doc """
  Empties every table and seeds Coast Range SAR as of `now`, in one transaction, so a
  report that runs meanwhile reads the old rows or the new, never none. Ids start from 1
  each time.
  """
  def reseed!(now \\ now()) do
    transaction(fn ->
      # Two servers can boot at once, and the second one's rows would take the first's ids.
      query!("SELECT pg_advisory_xact_lock(hashtext('reseed_sample'))")
      query!("SET CONSTRAINTS ALL DEFERRED")
      Enum.each(tables(), &query!(~s(DELETE FROM "#{&1}")))
      Enum.each(sequences(), &query!(~s(ALTER SEQUENCE "#{&1}" RESTART)))
      organization = insert!(CoastRange.organization())
      attrs = %{organization_id: organization.id}
      rows = SeedCoastRange.call(__MODULE__, now, attrs)
      SeedCoastRange.insert(__MODULE__, SilverBasin.build(now), attrs)
      rows
    end)
  end

  # Every table the migrations made, but their own record of what ran.
  defp tables do
    %{rows: rows} =
      query!(
        "SELECT tablename FROM pg_tables WHERE schemaname = current_schema() AND tablename != 'schema_migrations'"
      )

    List.flatten(rows)
  end

  defp sequences do
    %{rows: rows} =
      query!("SELECT sequencename FROM pg_sequences WHERE schemaname = current_schema()")

    List.flatten(rows)
  end

  @doc "Coast Range SAR's team, or nil before it is seeded."
  def team, do: one(from(t in Team, where: t.subdomain == "coastrange"))
end
