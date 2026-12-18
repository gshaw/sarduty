defmodule App.Operation.RecoverEquipmentBatch do
  @moduledoc """
  Settles what D4H never answered for in an equipment batch (#1224). `find/5` reads the
  team's equipment now and lists what could be the item, place, group, or category that
  was asked for. A team admin says which it is (`match/6`), which keeps its D4H id for
  the items after it, or, with none listed, that it's missing (`missing/5`), which lets
  the next send ask for it again. Each reads D4H again, so neither goes by an old list.

  `step` is `{:item, id}` or `{:setup, id}`. Every error is a reason for
  ChangeEquipmentBatch.error_text/1.
  """

  alias App.Adapter.D4H
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentBatchSetup
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentPlace
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.RunEquipmentBatch
  alias App.Operation.SendEquipmentBatch
  alias App.Repo
  alias App.ViewData.EquipmentBatchTree
  alias App.ViewData.EquipmentList

  @doc "What D4H has now that could be `step`: `{:ok, [%{d4h_id:, title:, detail:}]}`."
  def find(team, who, batch_id, step, now) do
    with {:ok, tree, record} <- open(team, who, batch_id, step, now), do: candidates(tree, record)
  end

  @doc "Says `step` is the one D4H has as `d4h_id`, one `find/5` lists."
  def match(team, who, batch_id, step, d4h_id, now) do
    with {:ok, tree, record} <- open(team, who, batch_id, step, now),
         {:ok, candidates} <- candidates(tree, record) do
      if Enum.any?(candidates, &(&1.d4h_id == d4h_id)),
        do: settle(team, who, batch_id, step, now, {:added, d4h_id, nil}),
        else: {:error, "#{service(team)} doesn't have that now. Look again."}
    end
  end

  @doc "Says D4H doesn't have `step`. Refused while anything there could be it."
  def missing(team, who, batch_id, step, now) do
    with {:ok, tree, record} <- open(team, who, batch_id, step, now),
         {:ok, candidates} <- candidates(tree, record) do
      if candidates == [],
        do: settle(team, who, batch_id, step, now, :unsent),
        else: {:error, "#{service(team)} has #{record.title} now. Select the match."}
    end
  end

  defp service(team), do: D4H.service_name(team)

  # The read is after the check that it's theirs to ask, and outside the transaction.
  defp open(team, who, batch_id, step, now) do
    with %EquipmentBatch{status: :needs_attention} = batch <-
           EquipmentBatch.open(team, who, batch_id, :admin, now),
         {:ok, tree} <- read(team, batch),
         {:ok, record} <- unknown(tree, step) do
      {:ok, tree, record}
    else
      nil -> {:error, :gone}
      %EquipmentBatch{} -> {:error, :closed}
      error -> error
    end
  end

  defp read(team, batch) do
    with {:error, error} <- SendEquipmentBatch.refresh(team, batch),
         do: {:error, D4H.error_text(team, error)}
  end

  defp unknown(tree, {kind, id}) do
    steps = if kind == :item, do: tree.drafts, else: tree.setups

    case Enum.find(steps, &(&1.id == id)) do
      %{outcome: :unknown} = record -> {:ok, record}
      _settled -> {:error, "This is settled already."}
    end
  end

  defp settle(team, who, batch_id, step, now, outcome) do
    ChangeEquipmentBatch.run(team, who, batch_id, :admin, now, fn tree ->
      with {:ok, record} <- unknown(tree, step), do: {:ok, save!(record, outcome)}
    end)
  end

  defp save!(record, :unsent),
    do: record |> Ecto.Changeset.change(outcome: :unsent, failure: nil) |> Repo.update!()

  defp save!(record, outcome), do: RunEquipmentBatch.record!(record, outcome)

  # An item is one the copy first had after the send began, in the same place under the
  # same name, or anywhere with its barcode, which nothing had before. One another item of
  # the batch is already is out.
  defp candidates(tree, %EquipmentBatchItem{} = draft) do
    taken = for %{d4h_id: id} when is_integer(id) <- tree.drafts, do: id

    {:ok,
     for(
       {id, item} <- tree.copy,
       id not in taken and new?(tree, item) and could_be?(tree, draft, item),
       do: %{d4h_id: id, title: item.title, detail: EquipmentList.where_of(item)}
     )}
  end

  defp candidates(tree, %EquipmentBatchSetup{kind: :place} = setup) do
    {:ok,
     for(
       place <- EquipmentPlace.get_all(tree.team),
       same_title?(setup, place),
       do: %{d4h_id: place.d4h_location_id, title: place.title, detail: nil}
     )}
  end

  defp candidates(tree, %EquipmentBatchSetup{kind: :category} = setup) do
    {:ok,
     for(
       kind <- tree.kinds,
       not kind.organization_owned and same_title?(setup, kind),
       do: %{d4h_id: kind.d4h_kind_id, title: kind.title, detail: nil}
     )}
  end

  defp candidates(tree, %EquipmentBatchSetup{kind: :group} = setup) do
    case SendEquipmentBatch.read_groups(tree.team) do
      {:ok, groups} ->
        {:ok,
         for(
           group <- groups,
           not group.organization_owned and same_title?(setup, group),
           do: %{d4h_id: group.d4h_group_id, title: group.title, detail: nil}
         )}

      {:error, error} ->
        {:error, D4H.error_text(tree.team, error)}
    end
  end

  defp could_be?(tree, draft, item) do
    same_code?(draft, item) or
      (same_title?(draft, item) and EquipmentBatchTree.d4h_place(tree, draft) == place(item))
  end

  defp new?(%{batch: %{sent_at: %DateTime{} = sent_at}}, item),
    do: DateTime.compare(item.inserted_at, sent_at) != :lt

  defp new?(_tree, _item), do: true

  defp same_title?(a, b),
    do: EquipmentBatchSetup.title_key(a.title) == EquipmentBatchSetup.title_key(b.title)

  defp same_code?(draft, item) do
    key = EquipmentItem.claim_key(draft.barcode)
    key != "" and key == EquipmentItem.claim_key(item.barcode)
  end

  defp place(%EquipmentItem{d4h_container_id: id}) when is_integer(id), do: {:item, id}
  defp place(%EquipmentItem{d4h_location_id: id}), do: {:place, id}
end
