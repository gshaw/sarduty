defmodule Web.HoneybadgerNoticeTest do
  # Not async: the trace on Honeybadger's client would catch another test's notices.
  use ExUnit.Case, async: false

  @moduletag :capture_log

  setup do
    server = start_supervised!({Bandit, plug: Web.Endpoint, port: 0, ip: :loopback})
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)

    # cspell:ignore whereis -- Elixir's Process.whereis/1, which finds a named process
    client = Process.whereis(Honeybadger.Client)
    :erlang.trace(client, true, [:receive])
    on_exit(fn -> :erlang.trace(client, false, [:receive]) end)

    event = [:thousand_island, :connection, :stop]
    :telemetry.attach(__MODULE__, event, &__MODULE__.connection_stopped/4, self())
    on_exit(fn -> :telemetry.detach(__MODULE__) end)

    %{port: port, client: client}
  end

  def connection_stopped(_event, _measurements, _metadata, test),
    do: send(test, :connection_stopped)

  test "a crashed request sends one notice, the router's, with the request", %{
    port: port,
    client: client
  } do
    # The request has no sandbox checkout, so its first query raises
    # DBConnection.OwnershipError: a crash that no fix to the app can take away.
    url = "http://127.0.0.1:#{port}/api/v1/cards/K7Q4M-2XA9H"
    response = Req.get!(url, headers: [host: "verify.sarduty.test"], retry: false)

    assert response.status == 500

    # Bandit logs the crash after the 500 goes out, Honeybadger's logger backend
    # hears it in Logger's own process, and the client traces a cast only once it
    # takes it in, so wait for all three.
    assert_receive :connection_stopped, 2_000
    Logger.flush()
    :sys.get_state(client)
    ref = :erlang.trace_delivered(client)
    assert_receive {:trace_delivered, ^client, ^ref}

    assert_received {:trace, ^client, :receive, {:"$gen_cast", {:notice, notice}}}
    refute_received {:trace, ^client, :receive, {:"$gen_cast", {:notice, _}}}
    assert notice.error.class == "DBConnection.OwnershipError"
    assert notice.request.url =~ "/v1/cards/"
    assert notice.request.component == "Web.CardApiController"
  end
end
