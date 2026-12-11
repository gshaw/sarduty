import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/sarduty start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :sarduty, Web.Endpoint, server: true
end

# Tests read no environment variables: their values are in config/test.exs and
# test/test_helper.exs, so any checkout runs `mix test` without .mise.local.toml.
if config_env() != :test do
  # Without it, dev draws maps on a plain background.
  config :sarduty, App.Adapter.Mapbox,
    access_token:
      if(config_env() == :prod,
        do: System.fetch_env!("MAPBOX_ACCESS_TOKEN"),
        else: System.get_env("MAPBOX_ACCESS_TOKEN")
      )

  # SAR Duty Records (docs/records.md) is records.sarduty.com. Dev can call a local copy.
  if config_env() == :dev and System.get_env("RECORDS_HOST") do
    config :sarduty, :records_host, System.get_env("RECORDS_HOST")
  end

  # SAR Duty's own key for deleting a team in Records (App.Adapter.D4H.delete_records_team/1,
  # #889): Records' SARDUTY_KEY. Unset, deleting a Records team is refused.
  if key = System.get_env("RECORDS_SARDUTY_KEY") do
    config :sarduty, :records_sarduty_key, key
  end

  # The file store in S3 (docs/files.md): sarduty-files in production, sarduty-files-dev
  # in dev when its key is set. Tests use a scratch folder.
  if System.get_env("FILES_BUCKET") not in [nil, ""] do
    config :sarduty, App.Adapter.FileStore,
      bucket: System.fetch_env!("FILES_BUCKET"),
      region: System.get_env("FILES_REGION", "ca-west-1"),
      access_key_id: System.fetch_env!("FILES_ACCESS_KEY_ID"),
      secret_access_key: System.fetch_env!("FILES_SECRET_ACCESS_KEY")
  end

  # Clean up (App.Adapter.CleanUp, docs/photos.md#clean-up) is off without the headshot
  # service's URL and key. Dev can run the stand-in instead, which needs no service: it
  # cuts a photo to a centred square.
  clean_up_url = System.get_env("CLEAN_UP_URL", "")
  clean_up_key = System.get_env("CLEAN_UP_KEY", "")

  cond do
    clean_up_url != "" and clean_up_key != "" ->
      config :sarduty, App.Adapter.CleanUp, mode: :headshot, url: clean_up_url, key: clean_up_key

    config_env() == :dev and System.get_env("CLEAN_UP") == "stand-in" ->
      config :sarduty, App.Adapter.CleanUp, mode: :stand_in

    true ->
      nil
  end

  # The key a script sends to make a test demo, for checking SAR Duty on a live server
  # (docs/demo.md). Without it, only visitors' demos can be made.
  config :sarduty, :demo_test_key, System.get_env("DEMO_TEST_KEY")

  config :sarduty, :healthchecks_url, System.get_env("HEALTHCHECKS_URL")
  # Its own Healthchecks check, with a 10-minute period, for the D4H sync (#163).
  config :sarduty, :healthchecks_sync_url, System.get_env("HEALTHCHECKS_SYNC_URL")

  # Apple Wallet passes for member ID cards. Optional: without them the ID Card tab
  # offers no pass. The certificate and key are PEM text.
  config :sarduty, :apple_pass,
    pass_type_id: System.get_env("APPLE_PASS_TYPE_ID"),
    team_id: System.get_env("APPLE_TEAM_ID"),
    certificate: System.get_env("APPLE_PASS_CERTIFICATE"),
    private_key: System.get_env("APPLE_PASS_PRIVATE_KEY")

  # Google Wallet passes for member ID cards. Optional, like Apple's. The service account
  # is the key file's JSON. Google refuses a pass whose images it can't load, and it can't
  # reach a dev server, so only production passes have a logo and photo, and only
  # production's class asks Google for save and delete callbacks.
  config :sarduty, :google_wallet,
    issuer_id: System.get_env("GOOGLE_WALLET_ISSUER_ID"),
    service_account: System.get_env("GOOGLE_WALLET_SERVICE_ACCOUNT"),
    images: config_env() == :prod,
    callbacks: config_env() == :prod

  # Twilio, for texting login codes. Optional: without all four, there is no text login.
  # Dev only logs texts unless DEV_SEND_SMS is set, like DEV_SEND_EMAIL for mail. Tests
  # turn text login on themselves.
  config :sarduty, App.Adapter.Twilio,
    account_sid: System.get_env("TWILIO_ACCOUNT_SID"),
    api_key_sid: System.get_env("TWILIO_API_KEY_SID"),
    api_key_secret: System.get_env("TWILIO_API_KEY_SECRET"),
    from_number: System.get_env("TWILIO_FROM_NUMBER"),
    deliver: config_env() == :prod or System.get_env("DEV_SEND_SMS") == "true"
end

# The Claude API, for AI writing (docs/ai-writing.md). Optional: without the key, AI
# writing is off. Tests ignore it and stub the API.
if config_env() != :test do
  config :sarduty, App.Adapter.Claude, api_key: System.get_env("ANTHROPIC_API_KEY")
end

if config_env() == :prod do
  config :sarduty, Web.Endpoint,
    secret_key_base: System.fetch_env!("SECRET_KEY_BASE"),
    http: [
      ip: {0, 0, 0, 0},
      port: String.to_integer(System.get_env("PORT", "8080"))
    ],
    url: [
      host: System.fetch_env!("PHX_HOST"),
      port: 443,
      scheme: "https"
    ],
    # The verify site's LiveView connects from its own host (Web.VerifyHost). Not :conn:
    # behind Fly's proxy the app sees http on 8080, which no browser origin matches.
    check_origin: [
      "//#{System.fetch_env!("PHX_HOST")}",
      "//verify.#{System.fetch_env!("PHX_HOST")}"
    ]

  # Fly's own host for the app, sent to PHX_HOST (Web.FlyHostRedirect). Exact hosts only.
  config :sarduty, :redirect_hosts, ["#{System.get_env("FLY_APP_NAME", "sarduty")}.fly.dev"]

  config :sarduty, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :sarduty, App.Repo,
    database: System.fetch_env!("DATABASE_PATH"),
    # As many as Oban's job slots, so busy jobs can't leave pages without one.
    pool_size: String.to_integer(System.get_env("DATABASE_POOL_SIZE") || "10")

  # Beside the database on the volume, so a deploy runs only new migrations on it. Not in
  # litestream.yml: it is rebuilt at every boot.
  config :sarduty, App.SampleRepo,
    database: Path.join(Path.dirname(System.fetch_env!("DATABASE_PATH")), "sarduty_sample.db")

  # Copies of a team's rows that a team delete takes first, on the volume for 7 days. Not in
  # litestream.yml, which replicates only the database.
  config :sarduty, App.Operation.DeleteTeam,
    snapshot_dir: Path.join(Path.dirname(System.fetch_env!("DATABASE_PATH")), "deleted-teams")

  # Beside the database on the volume, so it outlives a deploy (#416).
  config :sarduty, App.Repo.SlowLog,
    file: Path.join(Path.dirname(System.fetch_env!("DATABASE_PATH")), "repo_slow.log")

  config :sarduty, App.Vault,
    ciphers: [
      default: {
        Cloak.Ciphers.AES.GCM,
        tag: "AES.GCM.V1", iv_length: 12, key: Base.decode64!(System.fetch_env!("CLOAK_KEY"))
      }
    ]

  # Litestream's replica (litestream.yml), for Adminland's backup check (#789). The
  # bucket and path repeat litestream.yml's; the keys are the ones Litestream reads.
  config :sarduty, App.Adapter.R2,
    account_id: System.fetch_env!("CLOUDFLARE_ACCOUNT_ID"),
    bucket: "sarduty-db",
    path: "database",
    access_key_id: System.get_env("R2_ACCESS_KEY_ID"),
    secret_access_key: System.get_env("R2_SECRET_ACCESS_KEY")

  config :sarduty, App.Mailer,
    adapter: App.Adapter.CloudflareEmail,
    account_id: System.fetch_env!("CLOUDFLARE_ACCOUNT_ID"),
    api_token: System.fetch_env!("CLOUDFLARE_EMAIL_TOKEN")
end
