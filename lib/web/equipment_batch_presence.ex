defmodule Web.EquipmentBatchPresence do
  @moduledoc """
  Who has an equipment batch open on their phone now, and where in it (#1224), so a crew
  on both sides of a truck sees which compartments are taken. It locks nothing, and goes
  when the page closes; where someone was, for coming back, is
  App.Model.EquipmentBatchPosition.
  """
  use Phoenix.Presence, otp_app: :sarduty, pubsub_server: App.PubSub

  alias App.Model.EquipmentBatch
  alias App.ViewData.EquipmentBatchTree

  # The time keeps 2 databases with the same ids, as tests have, apart.
  defp presence_topic(%EquipmentBatch{} = batch),
    do: "presence:" <> EquipmentBatch.topic(batch) <> ":#{batch.inserted_at}"

  @doc "Says the page's person is in `place`, and tells this page when anyone moves."
  def enter(batch, user, name, place) do
    topic = presence_topic(batch)
    Phoenix.PubSub.subscribe(App.PubSub, topic)
    {:ok, _ref} = track(self(), topic, user.id, %{name: name, place: place})
    :ok
  end

  @doc """
  The names of everyone but `user` with each place directly in `place` open, or anything
  inside it: `%{child_place => [name]}`.
  """
  def working(batch, tree, user, place) do
    batch
    |> presence_topic()
    |> list()
    |> Enum.reject(fn {user_id, _entry} -> user_id == to_string(user.id) end)
    |> Enum.flat_map(fn {_user_id, %{metas: metas}} -> metas end)
    |> Enum.flat_map(&branch(&1, tree, place))
    |> Enum.uniq()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {child, names} -> {child, Enum.sort(names)} end)
  end

  defp branch(%{name: name, place: at}, tree, place) do
    with {:ok, chain} <- EquipmentBatchTree.chain(tree, at),
         [^place, child | _deeper] <- Enum.drop_while(chain, &(&1 != place)) do
      [{child, name}]
    else
      _elsewhere -> []
    end
  end
end
