# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :sarduty,
  ecto_repos: [App.Repo],
  generators: [timestamp_type: :utc_datetime]

# Configures the endpoint
config :sarduty, Web.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: Web.ErrorHTML, json: Web.ErrorJSON],
    layout: false
  ],
  pubsub_server: App.PubSub,
  # cspell:ignore VdFiDhpc
  live_view: [signing_salt: "VdFiDhpc"]

config :sarduty, App.Vault,
  ciphers: [
    default: {
      Cloak.Ciphers.AES.GCM,
      tag: "AES.GCM.V1",
      iv_length: 12,
      key: Base.decode64!("D7Lfe2YebDGeefH/D6C0oBasmaWM8iu8FkF0mMTwe9g=")
      # 32 |> :crypto.strong_rand_bytes() |> Base.encode64()
      # https://hexdocs.pm/cloak_ecto/install.html
    }
  ]

# Swoosh's API client is only for its built-in adapters. App.Adapter.CloudflareEmail
# calls Req itself. Its default client needs hackney, which we don't have.
config :swoosh, api_client: false

# Email is kept in the Outbox (docs/outbox.md) unless a real adapter is set: dev sends
# nothing, test uses Swoosh's test adapter, and prod sets Cloudflare's in runtime.exs.
config :swoosh, local: false
config :sarduty, App.Mailer, adapter: App.Adapter.Outbox

# Configure Timezone database: https://github.com/lau/tzdata
config :elixir, :time_zone_database, Tzdata.TimeZoneDatabase

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.28.2",
  default: [
    args:
      ~w(js/app.js js/styles.js --bundle --splitting --format=esm --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --loader:.wasm=file --public-path=/assets/js --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.3",
  default: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__)
  ]

# Configures Elixir's Logger
config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# SQLite allows one writer at a time, so a write waits up to 30 s for the lock rather
# than fail. Before exqlite 0.42, a connection waiting here froze any process that freed
# one of its statements, even the lock's holder, for the whole wait (#416). A
# deferred transaction that reads and then writes never waits, whatever busy_timeout
# says, and Oban's stager does that every second. Immediate transactions take the
# write lock at BEGIN, so they wait like any other write (#385).
config :sarduty, App.Repo, busy_timeout: 30_000, default_transaction_mode: :immediate

# Coast Range SAR's own database (#816). Not in ecto_repos: App.SampleRepo.prepare/1
# migrates and seeds it at boot. Reports only read it, so two connections run two at once.
config :sarduty, App.SampleRepo,
  busy_timeout: 5_000,
  default_transaction_mode: :immediate,
  pool_size: 2,
  log: false

# Precompiled NIFs: GitHub's release redirect sends more headers than OTP 29's :httpc
# accepts, so a download from there fails (#497). exqlite builds from the SQLite source
# it ships, and mdex_native downloads from its own Cloudflare mirror. vix builds against
# the system libvips (VIX_COMPILATION_MODE in the Dockerfile and CI).
config :exqlite, force_build: true
config :mdex_native, artifact_source: :cloudflare

# Configure Oban
config :sarduty, Oban,
  engine: Oban.Engines.Lite,
  repo: App.Repo,
  # One sync at a time, so two teams' syncs never hold the SQLite write lock together.
  # Bulk is for fan-out, one job per email or card, so a long send never holds up a
  # login code and its PDFs leave the one CPU for pages. Files copies from D4H one file
  # at a time, to keep memory down (docs/jobs.md).
  queues: [default: 5, bulk: 2, refresh: 1, sync: 1, demos: 1, files: 1],
  # Lifeline puts back a job left executing by a restart, so it runs again rather than
  # sitting there for good; an hour is far longer than any team's refresh. Pruner keeps a
  # week of finished jobs for looking into a run; events keep the longer history.
  lifeline: [rescue_after: {1, :hour}],
  pruner: [max_age: {7, :days}],
  cron: [
    crontab: [
      # Queues the full refresh of each team not refreshed since 06:00 UTC, so a missed or
      # failed one heals within the hour rather than the next day.
      {"*/10 * * * *", App.Worker.ScheduleTeamRefreshesWorker},
      # The sync every 10 minutes (#163). The nightly full refresh is its safety net.
      {"*/10 * * * *", App.Worker.ScheduleTeamSyncsWorker},
      {"30 5 * * *", App.Worker.PruneEventsWorker},
      {"15 8 * * *", App.Worker.ReseedSampleWorker},
      # Try a demo (#857): deletes the demos past their time.
      {"5 * * * *", App.Worker.DemoTeamsWorker},
      # The morning emails (#847): each team's at 07:00 on its clock, healing until its
      # midnight. On the hour, so a half-hour zone gets its at 07:30.
      {"0 * * * *", App.Worker.ScheduleNotificationsWorker}
    ]
  ]

# Setting this replaces Phoenix's default of ["password"], so list it too. Each entry
# matches any param name that contains it: "token" covers attendance links, and "code"
# login, card and short link codes. Paths are filtered by Web.RequestLog.
config :phoenix, :filter_parameters, ["password", "access_key", "token", "code"]

# Honeybadger reports errors, and Insights sends request and job timings. It
# sends nothing in dev or test, or without HONEYBADGER_API_KEY. Its filter_keys match
# whole key names, so Web.HoneybadgerFilter also drops any key containing "key",
# "token", "code" or "password", and cuts secrets from paths, for errors and Insights
# alike; http_cookie drops the session cookie from the request headers. filter_args
# keeps function arguments, which can be members, out of backtraces, and
# filter_disable_assigns keeps LiveView assigns out of Insights for the same reason.
# Query events are off: the nightly refresh writes row by row, and they filled the
# plan's daily Insights cap.
config :honeybadger,
  app: :sarduty,
  environment_name: config_env(),
  insights_enabled: true,
  insights_config: %{ecto: %{disabled: true}},
  use_logger: true,
  # Web.Router reports every crash in a request; Bandit's log of it has no request.
  ignored_domains: [:bandit],
  ecto_repos: [App.Repo],
  filter: Web.HoneybadgerFilter,
  notice_filter: Web.HoneybadgerFilter,
  event_filter: Web.HoneybadgerFilter,
  filter_args: true,
  filter_disable_assigns: true,
  filter_keys: [
    :password,
    :current_password,
    :password_confirmation,
    :access_key,
    :new_d4h_access_key,
    :token,
    :code,
    :http_cookie,
    :__changed__,
    :flash,
    :_csrf_token
  ]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
