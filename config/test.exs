import Config

# Each checkout has its own databases, so two worktrees' tests never share one.
checkout =
  case __DIR__ |> Path.dirname() |> Path.basename() do
    "sarduty" -> ""
    name -> "_" <> String.replace(name, ~r/[^a-zA-Z0-9]+/, "_")
  end

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :sarduty, App.Repo,
  database: "sarduty_test#{checkout}#{System.get_env("MIX_TEST_PARTITION")}",
  hostname: "localhost",
  username: System.get_env("PGUSER", System.get_env("USER")),
  password: System.get_env("PGPASSWORD"),
  pool_size: 10,
  # On a busy Mac a test can wait longer than the default 50 ms for a connection.
  queue_target: 5_000,
  pool: Ecto.Adapters.SQL.Sandbox,
  # `mix test` migrates first, and the :warning level below isn't applied until the app
  # starts, so each migration query would print at :debug.
  log: false

# No sandbox: seeded once at boot, and tests only read it.
config :sarduty, App.SampleRepo,
  database: "sarduty_sample_test#{checkout}#{System.get_env("MIX_TEST_PARTITION")}",
  hostname: "localhost",
  username: System.get_env("PGUSER", System.get_env("USER")),
  password: System.get_env("PGPASSWORD")

# Coast Range SAR's date (App.SampleRepo.now/0): fixed, so its rows never move.
config :sarduty, :sample_now, ~U[2026-11-17 00:00:00Z]

# The file store (docs/files.md) is a scratch folder of this run's own, so two runs at
# once never share files. It goes when the run ends (test/test_helper.exs). A test turns
# the store off, or tries S3 against Req.Test, with App.FileStoreOff.
config :sarduty, App.Adapter.FileStore,
  dir: Path.join(System.tmp_dir!(), "sarduty-test-files-#{System.pid()}")

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :sarduty, Web.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "rYqm3F4wQPJc9aS9qVQ2JxHWcw6/UMk8sI5sRJK96i5s+vEMIQlMQ60BeVdcyZ89",
  server: false

# In test we don't send emails.
config :sarduty, App.Mailer, adapter: Swoosh.Adapters.Test

# The default adapter, since a test's queries never leave its sandbox.
# App.PubSub.PostgresTest tries the real one.
config :sarduty, App.PubSub, adapter: App.PubSub.Checked

config :sarduty, App.Lock, shared_connection: true

# Configure Oban for inline testing
config :sarduty, Oban, testing: :inline

# A test can freeze Service.Clock with App.Clock.freeze/1 (#995).
config :sarduty, freezable_clock: true

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Every D4H request goes to Req.Test. A test that doesn't stub D4H fails instead of
# calling the real API.
config :sarduty, App.Adapter.D4H,
  plug: {Req.Test, App.Adapter.D4H},
  # Retries stay on, so the retry paths are tested, without Req's 1 + 2 + 4 s backoff.
  retry_delay: fn _attempt -> 0 end

config :sarduty, :records_sarduty_key, "sarduty-test-key"

# Mapbox too: map images and the mileage report's lookups. "dummy" counts as configured
# but draws no map image.
config :sarduty, App.Adapter.Mapbox,
  access_token: "dummy",
  plug: {Req.Test, App.Adapter.Mapbox}

# Wallets start off; a test that needs one turns it on with App.ApplePassCredentials or
# App.GoogleWalletCredentials.
config :sarduty, :apple_pass, []
config :sarduty, :google_wallet, []

# Healthchecks pings too, when a test sets a check's URL.
config :sarduty, App.Adapter.Healthchecks, plug: {Req.Test, App.Adapter.Healthchecks}

# Adminland's check of the site's /health (#789).
config :sarduty, App.Adapter.Website, plug: {Req.Test, App.Adapter.Website}

config :sarduty, App.Adapter.CleanUp, plug: {Req.Test, App.Adapter.CleanUp}

# Wallet pass pushes go to Req.Test too, so no test reaches Apple.
config :sarduty, App.Adapter.APNs, plug: {Req.Test, App.Adapter.APNs}

# And so do Google Wallet's.
config :sarduty, App.Adapter.GoogleWallet, plug: {Req.Test, App.Adapter.GoogleWallet}

# And Twilio's, so no test sends a text. Text login stays off until a test turns it on
# with App.AccountsFixtures.text_login_fixture/0.
config :sarduty, App.Adapter.Twilio, plug: {Req.Test, App.Adapter.Twilio}, deliver: true

# And the Claude API's, so no test spends credit. A key is set so AI writing can be on.
config :sarduty, App.Adapter.Claude,
  plug: {Req.Test, App.Adapter.Claude},
  api_key: "test-key",
  retry: false

config :sarduty, Web.Components.AIWriting, test_delay_ms: 0

# Tests wait for the activity pages' and the Dashboard's reload, a second in production.
config :sarduty, Web.ActivityLive, reload_after_ms: 50
config :sarduty, Web.ActivityCollectionLive, reload_after_ms: 50
config :sarduty, Web.ActivityCalendarLive, reload_after_ms: 50
config :sarduty, Web.TeamDashboardLive, reload_after_ms: 50
