defmodule App.PubSub.Postgres do
  @moduledoc """
  Carries Phoenix.PubSub's messages between the servers through Postgres, with
  `LISTEN`/`NOTIFY`, so the servers never talk to each other (#109). Each server hands a
  message to its own pages itself, and this hands it to the others'.

  A broadcast inside a transaction reaches the other servers when it commits, and never if
  it rolls back. One sent while a server is reconnecting is lost to it: its pages are stale
  until their next reload, so a message says what changed and never holds the only copy.
  A message must not hold a secret or a whole record: send an id. In tests,
  App.PubSub.Checked fails on a record.
  """

  @behaviour Phoenix.PubSub.Adapter

  use GenServer

  alias App.Repo

  require Logger

  @channel "sarduty_pubsub"

  # Postgres refuses a notification of 8,000 bytes or more, so a longer one goes in parts.
  @part_bytes 7_500

  @impl Phoenix.PubSub.Adapter
  def node_name(adapter_name), do: :persistent_term.get({__MODULE__, adapter_name})

  @impl Phoenix.PubSub.Adapter
  def broadcast(adapter_name, topic, message, dispatcher),
    do: notify(node_name(adapter_name), {:all, topic, message, dispatcher})

  @impl Phoenix.PubSub.Adapter
  def direct_broadcast(adapter_name, node_name, topic, message, dispatcher),
    do: notify(node_name(adapter_name), {node_name, topic, message, dispatcher})

  # Always :ok, as PubSub tells this server's own pages only after it: they hear even when
  # the database is away.
  defp notify(from, envelope) do
    sql = "SELECT pg_notify($1, part) FROM unnest($2::text[]) AS part"

    case Repo.query(sql, [@channel, parts(from, envelope)], log: false) do
      {:ok, _result} -> :ok
      {:error, error} -> Logger.error("PubSub reached no other server: #{inspect(error)}")
    end

    :ok
  end

  @doc "Pure. A message as the notifications that carry it: who sent it, its id, and its place."
  def parts(from, envelope) do
    chunks = envelope |> :erlang.term_to_binary() |> Base.encode64() |> chunk()
    id = 9 |> :crypto.strong_rand_bytes() |> Base.url_encode64()
    count = length(chunks)

    for {chunk, n} <- Enum.with_index(chunks, 1), do: "#{from} #{id} #{n} #{count} #{chunk}"
  end

  defp chunk(<<part::binary-size(@part_bytes), rest::binary>>) when rest != "",
    do: [part | chunk(rest)]

  defp chunk(last), do: [last]

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.fetch!(opts, :adapter_name))

  @impl GenServer
  def init(opts) do
    node = 9 |> :crypto.strong_rand_bytes() |> Base.url_encode64()
    :persistent_term.put({__MODULE__, opts[:adapter_name]}, node)

    {:ok, listener} =
      Repo.config()
      |> Keyword.take([:hostname, :port, :database, :username, :password, :ssl])
      |> Keyword.merge(auto_reconnect: true, sync_connect: false)
      |> Postgrex.Notifications.start_link()

    _ref = Postgrex.Notifications.listen(listener, @channel)
    {:ok, %{pubsub: opts[:name], node: node, waiting: %{}}}
  end

  @impl GenServer
  def handle_info({:notification, _pid, _ref, @channel, part}, %{node: node} = state) do
    case String.split(part, " ", parts: 5) do
      [^node | _own] -> {:noreply, state}
      [_from, id, n, count, chunk] -> {:noreply, take(state, id, {n, count}, chunk)}
    end
  end

  # One transaction's notifications arrive together and in order, so a message's parts are
  # never mixed with another's, and the last one completes it.
  defp take(state, _id, {"1", "1"}, chunk), do: deliver(state, chunk)
  defp take(state, id, {"1", _count}, chunk), do: %{state | waiting: %{id => [chunk]}}

  defp take(%{waiting: waiting} = state, id, {n, count}, chunk) do
    case waiting do
      %{^id => chunks} when n == count ->
        deliver(%{state | waiting: %{}}, [chunk | chunks] |> Enum.reverse() |> Enum.join())

      %{^id => chunks} ->
        %{state | waiting: %{id => [chunk | chunks]}}

      _missed_the_start ->
        state
    end
  end

  defp deliver(%{node: node} = state, encoded) do
    # Not [:safe], which refuses the other server's references: long polling sends them.
    {to, topic, message, dispatcher} =
      encoded |> Base.decode64!() |> Plug.Crypto.non_executable_binary_to_term()

    if to in [:all, node],
      do: Phoenix.PubSub.local_broadcast(state.pubsub, topic, message, dispatcher)

    state
  end
end
