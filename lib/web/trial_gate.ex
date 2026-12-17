defmodule Web.TrialGate do
  @moduledoc """
  Keeps everyone without the trial's link out (App.Trial): any page opened with
  `?key=TRIAL_KEY` sets a cookie for 30 days. Every answer asks search engines to stay away.
  """
  @behaviour Plug

  import Plug.Conn

  alias Plug.Conn.Query

  @cookie "_sarduty_trial"
  @days30 30 * 24 * 60 * 60

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    conn = conn |> put_resp_header("x-robots-tag", "noindex, nofollow") |> fetch_query_params()

    cond do
      key?(conn.query_params["key"]) -> let_in(conn)
      known?(conn) -> conn
      true -> refuse(conn)
    end
  end

  defp key?(key), do: is_binary(key) and Plug.Crypto.secure_compare(key, key())

  # Without the key, so it isn't left in the address bar or sent on as a referrer.
  defp let_in(conn) do
    query = conn.query_params |> Map.delete("key") |> Query.encode()

    conn
    |> put_resp_cookie(@cookie, key_hash(),
      sign: true,
      max_age: @days30,
      http_only: true,
      secure: conn.scheme == :https,
      same_site: "Lax"
    )
    |> put_resp_header(
      "location",
      conn.request_path <> if(query == "", do: "", else: "?" <> query)
    )
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(302, "")
    |> halt()
  end

  # The key's hash, so a new key shuts out everyone the old one let in.
  defp known?(conn),
    do: fetch_cookies(conn, signed: [@cookie]).cookies[@cookie] == key_hash()

  defp refuse(conn) do
    conn
    |> put_resp_content_type("text/plain")
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(403, "This is a trial of SAR Duty. Open it with the link you were sent.")
    |> halt()
  end

  defp key, do: Application.fetch_env!(:sarduty, :trial_key)
  defp key_hash, do: :sha256 |> :crypto.hash(key()) |> Base.encode16()
end
