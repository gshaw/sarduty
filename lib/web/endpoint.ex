defmodule Web.Endpoint do
  use Phoenix.Endpoint, otp_app: :sarduty

  # The session will be stored in the cookie and signed,
  # this means its contents can be read but not tampered with.
  # Set :encryption_salt if you would also like to encrypt it.
  @session_options [
    store: :cookie,
    key: "_sarduty_session",
    signing_salt: "o5BANF2H",
    same_site: "Lax"
  ]

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [:user_agent, session: @session_options]],
    longpoll: [connect_info: [:user_agent, session: @session_options]]

  # The proxy's check, before anything that logs, reads the session, or checks the host.
  plug Web.Health

  plug :noindex_staging

  # Serve at "/" the static files from "priv/static" directory.
  #
  # You should set gzip to true if you are running phx.digest
  # when deploying your static files in production.
  plug Plug.Static,
    at: "/",
    from: :sarduty,
    gzip: not code_reloading?,
    only: Web.static_paths(),
    raise_on_missing_only: code_reloading?

  # Code reloading can be explicitly enabled under the
  # :code_reloader configuration of your endpoint.
  if code_reloading? do
    socket "/phoenix/live_reload/socket", Phoenix.LiveReloader.Socket
    plug Phoenix.LiveReloader
    plug Phoenix.CodeReloader
    plug Phoenix.Ecto.CheckRepoStatus, otp_app: :sarduty
  end

  plug Plug.RequestId
  # Web.RequestLog logs requests instead of Phoenix, with secrets cut from the path.
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint], log: false

  plug Plug.Parsers,
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"],
    json_decoder: Phoenix.json_library()

  plug Plug.MethodOverride
  plug Plug.Head
  plug Plug.Session, @session_options
  plug Web.Router

  defp noindex_staging(conn, _opts) do
    if App.Staging.on?(),
      do: Plug.Conn.put_resp_header(conn, "x-robots-tag", "noindex, nofollow"),
      else: conn
  end
end
