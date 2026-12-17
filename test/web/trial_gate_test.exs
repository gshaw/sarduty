defmodule Web.TrialGateTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test

  alias Web.TrialGate

  defp open(path, from \\ nil) do
    conn = %{conn(:get, path) | secret_key_base: String.duplicate("x", 64)}
    conn = if from, do: recycle_cookies(conn, from), else: conn
    TrialGate.call(conn, [])
  end

  test "no page opens without the key" do
    for path <- [
          "/",
          "/login?key=wrong",
          "/dev/outbox?key=",
          "/assets/css/app.css?key[]=test-trial-key"
        ] do
      conn = open(path)
      assert {conn.status, conn.halted} == {403, true}
      assert get_resp_header(conn, "x-robots-tag") == ["noindex, nofollow"]
    end
  end

  test "the link opens the page without its key, and every page after" do
    conn = open("/login?next=1&key=test-trial-key")
    assert {conn.status, get_resp_header(conn, "location")} == {302, ["/login?next=1"]}
    refute open("/teams/coastrange", conn).halted
  end
end
