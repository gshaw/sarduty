defmodule App.PubSub.PostgresTest do
  # Two servers on one database: each PubSub here is one, and no query is in a sandbox.
  use ExUnit.Case, async: false

  alias App.Repo
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    for name <- [:pubsub_one, :pubsub_two],
        do:
          start_supervised!({Phoenix.PubSub, name: name, adapter: App.PubSub.Postgres}, id: name)

    Phoenix.PubSub.subscribe(:pubsub_one, "topic")
    Phoenix.PubSub.subscribe(:pubsub_two, "topic")
    wait_until_listening()
  end

  # A listener connects after it starts.
  defp wait_until_listening do
    Phoenix.PubSub.subscribe(:pubsub_one, "ready")
    Phoenix.PubSub.subscribe(:pubsub_two, "ready")
    ready(:pubsub_one, :pubsub_two)
    ready(:pubsub_two, :pubsub_one)
  end

  defp ready(from, to) do
    broadcast(from, "ready", {from, to})
    assert_receive {^from, ^to}

    receive do
      {^from, ^to} -> :ok
    after
      100 -> ready(from, to)
    end
  end

  defp broadcast(pubsub, topic, message),
    do: Sandbox.unboxed_run(Repo, fn -> Phoenix.PubSub.broadcast(pubsub, topic, message) end)

  test "a message reaches both servers' pages, once each" do
    assert broadcast(:pubsub_one, "topic", {:synced, ["members"]}) == :ok
    assert_receive {:synced, ["members"]}
    assert_receive {:synced, ["members"]}
    refute_receive {:synced, _lists}, 50
  end

  test "a message longer than one notification arrives whole" do
    long = Enum.map(1..5_000, &"Member #{&1}")
    broadcast(:pubsub_two, "topic", {:long, long})
    assert_receive {:long, ^long}
    assert_receive {:long, ^long}
  end

  test "a broadcast in a transaction reaches the other server only when it commits" do
    Sandbox.unboxed_run(Repo, fn ->
      Repo.transaction(fn ->
        Phoenix.PubSub.broadcast(:pubsub_one, "topic", :changed)
        assert_receive :changed
        refute_receive :changed, 50
      end)

      assert_receive :changed

      Repo.transaction(fn ->
        Phoenix.PubSub.broadcast(:pubsub_one, "topic", :undone)
        Repo.rollback(:no)
      end)
    end)

    assert_receive :undone
    refute_receive :undone, 50
  end

  # A long poll that lands on the server without its page sends one (Phoenix.Transports.LongPoll).
  test "a message with the other server's reference arrives" do
    node = "sarduty@other-#{System.unique_integer([:positive])}"
    own = Atom.to_string(node())

    chunk =
      {:all, "topic", {:subscribe, make_ref()}, Phoenix.PubSub}
      |> :erlang.term_to_binary()
      |> String.replace(<<byte_size(own), own::binary>>, <<byte_size(node), node::binary>>)
      |> Base.encode64()

    Sandbox.unboxed_run(Repo, fn ->
      Repo.query!("SELECT pg_notify('sarduty_pubsub', $1)", ["other id 1 1 " <> chunk])
    end)

    assert_receive {:subscribe, ref}
    assert ref |> node() |> Atom.to_string() == node
    assert_receive {:subscribe, ^ref}
  end
end
