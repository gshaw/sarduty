defmodule App.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  alias App.Worker.ErrorReporter

  # credo:disable-for-next-line Credo.Check.Readability.ImplTrue
  @impl true
  def start(_type, _args) do
    App.Release.migrate()
    App.SampleRepo.prepare()

    :ok = Oban.Telemetry.attach_default_logger()
    :ok = ErrorReporter.attach()
    :ok = Web.RequestLog.attach()

    children = [
      App.Repo,
      App.SampleRepo,
      # Before Oban, whose jobs call each team's host.
      %{id: App.Staging, start: {App.Application, :prepare_staging, []}, restart: :temporary},
      # Before Oban: jobs broadcast refresh progress, and children stop in reverse
      # order, so a job still draining at shutdown needs PubSub running. After the Repo,
      # which carries its messages between servers.
      {Phoenix.PubSub, [name: App.PubSub] ++ Application.get_env(:sarduty, App.PubSub, [])},
      Web.EquipmentBatchPresence,
      App.Vault,
      {Oban, Application.fetch_env!(:sarduty, Oban)},
      # Work a page starts that must finish if the person leaves it, such as Add files.
      {Task.Supervisor, name: App.TaskSupervisor},
      # Start to serve requests, typically the last entry
      Web.Endpoint
    ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: App.Supervisor]
    Supervisor.start_link(children, opts)
  end

  @doc false
  def prepare_staging do
    App.Staging.move_records_teams()
    :ignore
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  # credo:disable-for-next-line Credo.Check.Readability.ImplTrue
  @impl true
  def config_change(changed, _new, removed) do
    Web.Endpoint.config_change(changed, removed)
    :ok
  end
end
