defmodule Web.CSPTest do
  use Web.ConnCase

  defp assert_policy(conn) do
    assert html_response(conn, 200)

    assert get_resp_header(conn, "content-security-policy") == [
             "object-src 'none'; base-uri 'self'; frame-ancestors 'self'"
           ]

    assert get_resp_header(conn, "content-security-policy-report-only") == []
  end

  test "an app page enforces the policy", %{conn: conn} do
    conn |> get("/styles") |> assert_policy()
  end

  test "a verify page enforces the same policy", %{conn: conn} do
    conn
    |> Map.put(:host, Web.VerifyHost.host())
    |> put_req_header("cf-connecting-ip", "10.5.#{System.unique_integer([:positive])}")
    |> get("/")
    |> assert_policy()
  end

  test "no template has an inline script or an on…= handler" do
    files = Path.wildcard("lib/**/*.{ex,heex}")
    inline_script = ~r/<script(?![^>]*\bsrc=)[^>]*>/
    handler = ~r/\son[a-z]+=["{]/

    offenders =
      for file <- files,
          {line, n} <- file |> File.read!() |> String.split("\n") |> Enum.with_index(1),
          line =~ inline_script or line =~ handler,
          do: "#{file}:#{n}: #{String.trim(line)}"

    assert offenders == [], "Move it to assets/js (Web.CSP):\n" <> Enum.join(offenders, "\n")
  end
end
