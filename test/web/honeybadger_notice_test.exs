defmodule Web.HoneybadgerNoticeTest do
  # Not async: the trace on Honeybadger's client would catch another test's notices.
  use ExUnit.Case, async: false

  @moduletag :capture_log

  setup do
    server = start_supervised!({Bandit, plug: Web.Endpoint, port: 0, ip: :loopback})
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)

    client = Process.whereis(Honeybadger.Client)
    :erlang.trace(client, true, [:receive])
    on_exit(fn -> :erlang.trace(client, false, [:receive]) end)

    %{port: port, client: client}
  end

  test "a crashed request sends one notice, the router's, with the request", %{
    port: port,
    client: client
  } do
    # The request has no sandbox checkout, so its first query raises
    # DBConnection.OwnershipError: a crash that no fix to the app can take away.
    url = ~c"http://127.0.0.1:#{port}/api/v1/cards/K7Q4M-2XA9H"
    headers = [{~c"host", ~c"verify.sarduty.test"}]

    assert {:ok, {{_, 500, _}, _, _}} = :httpc.request(:get, {url, headers}, [], [])

    assert_receive {:trace, ^client, :receive, {:"$gen_cast", {:notice, notice}}}, 2_000
    assert notice.error.class == "DBConnection.OwnershipError"
    assert notice.request.url =~ "/v1/cards/"
    assert notice.request.component == "Web.CardApiController"

    refute_receive {:trace, ^client, :receive, {:"$gen_cast", {:notice, _}}}, 1_000
  end
end
