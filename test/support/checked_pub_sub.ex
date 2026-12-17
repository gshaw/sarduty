defmodule App.PubSub.Checked do
  @moduledoc """
  Tests' PubSub: one server's, and it raises on a broadcast that holds a database record.
  In production a broadcast goes through Postgres (App.PubSub.Postgres), and a member with
  their team would carry the team's D4H key there.
  """
  @behaviour Phoenix.PubSub.Adapter

  alias Phoenix.PubSub.PG2

  @impl Phoenix.PubSub.Adapter
  def child_spec(opts), do: PG2.child_spec(opts)

  @impl Phoenix.PubSub.Adapter
  defdelegate node_name(adapter_name), to: PG2

  @impl Phoenix.PubSub.Adapter
  def broadcast(adapter_name, topic, message, dispatcher) do
    if record = record(message),
      do: raise("a broadcast on #{topic} holds a #{inspect(record)}: send its id")

    PG2.broadcast(adapter_name, topic, message, dispatcher)
  end

  @impl Phoenix.PubSub.Adapter
  defdelegate direct_broadcast(adapter_name, node_name, topic, message, dispatcher), to: PG2

  defp record(%{__meta__: _meta, __struct__: module}), do: module
  defp record(%{} = map), do: map |> Map.values() |> record()
  defp record(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> record()
  defp record([head | rest]), do: record(head) || record(rest)
  defp record(_value), do: nil
end
