defmodule App.Operation.SendEquipmentBatch do
  @moduledoc """
  A team admin sends a reviewed batch (#1224) to D4H: the place, groups, and categories
  its items need, then the items from the outside in, each inside the id D4H gave the one
  before it, then their photos. Every write is a change set of its own (SendBatchStep),
  and the send runs apart from the page (RunEquipmentBatch).

  The batch is claimed in one transaction, only as it was reviewed: the same `version`
  and the same `fingerprint` (EquipmentBatchTree.fingerprint/1). Then the team's
  equipment is read whole and copied, and the batch checked against it. If D4H can't be
  read, or that copy changes what the review showed, nothing is sent.

  The first item or setup D4H refuses, or doesn't answer for, stops the rest of the
  items. A photo that doesn't go stops nothing. What's left is reviewed and sent again as
  a batch of its own; RecoverEquipmentBatch settles what D4H didn't answer for first.
  """

  alias App.Adapter.D4H
  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentKind
  alias App.Model.Team
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.RefreshD4HData.UpsertEquipmentItems
  alias App.Operation.RunEquipmentBatch
  alias App.Operation.SaveEquipmentBatchCategories
  alias App.Operation.SaveEquipmentItem
  alias App.Operation.SendBatchStep
  alias App.Repo
  alias App.ViewData.EquipmentBatchTree
  alias App.ViewModel.EquipmentItemFormViewModel

  require Logger

  @doc """
  Starts the send of `batch` as the review showed it. `{:ok, batch}` once it's claimed,
  while the send goes on, or `{:error, reason}` for ChangeEquipmentBatch.error_text/1.
  """
  def call(team, who, %EquipmentBatch{} = batch, version, fingerprint, now) do
    result =
      RunEquipmentBatch.start(
        batch,
        fn -> claim(team, who, batch, {version, fingerprint}, now) end,
        fn batch -> send_batch(team, who.user, batch, fingerprint) end
      )

    # Its crew isn't asked to add to it now.
    with {:ok, _batch} <- result, do: Team.to_do_changed(team.id)
    result
  end

  defp claim(team, who, batch, reviewed, now) do
    ChangeEquipmentBatch.run(team, who, batch.id, :admin, now, fn tree ->
      if same?(tree, reviewed),
        do:
          {:ok,
           tree.batch
           |> Ecto.Changeset.change(status: :sending, send_error: nil)
           |> Repo.update!()},
        else: {:error, :batch_changed}
    end)
  end

  defp same?(tree, {version, fingerprint}) do
    tree.batch.version == version and EquipmentBatchTree.fingerprint(tree) == fingerprint and
      clear?(tree)
  end

  defp clear?(tree), do: tree |> EquipmentBatchTree.problems() |> EquipmentBatchTree.clear?()

  defp send_batch(team, user, batch, fingerprint) do
    team = Repo.get!(Team, team.id)

    with {:ok, tree} <- refresh(team, batch),
         :ok <- as_reviewed(tree, fingerprint),
         :ok <- picked_groups(team, tree) do
      send_tree(team, user, batch, tree)
    else
      {:error, %D4H.Error{} = error} ->
        RunEquipmentBatch.finish!(batch, "#{D4H.error_text(team, error)} Nothing was sent.")

      {:error, text} ->
        RunEquipmentBatch.finish!(batch, text)
    end
  end

  defp as_reviewed(tree, fingerprint) do
    if EquipmentBatchTree.fingerprint(tree) == fingerprint and clear?(tree),
      do: :ok,
      else: {:error, ChangeEquipmentBatch.error_text(:batch_changed)}
  end

  # Groups aren't in the team's copy, so they're read here, only for a batch with a
  # category that goes in one picked from D4H's.
  defp picked_groups(team, tree) do
    setups = EquipmentBatchTree.needed_setups(tree)

    case Enum.filter(setups, &is_integer(&1.group_d4h_id)) do
      [] ->
        :ok

      categories ->
        with {:ok, groups} <- read_groups(team), do: still_there(team, categories, groups)
    end
  end

  defp still_there(team, categories, groups) do
    ids = groups |> SaveEquipmentBatchCategories.own_groups() |> MapSet.new(& &1.d4h_group_id)

    case Enum.find(categories, &(&1.group_d4h_id not in ids)) do
      nil ->
        :ok

      %{title: title} ->
        {:error,
         "#{title}'s group is gone from #{D4H.service_name(team)}. " <>
           "Choose another category for its items."}
    end
  end

  @doc """
  Reads all of the team's equipment from D4H and copies it. `{:ok, tree}` from the new
  copy, or `{:error, %D4H.Error{}}` with the old copy as it was.
  """
  def refresh(team, batch) do
    equipment = team |> D4H.build_context_from_team() |> D4H.fetch_equipment()
    UpsertEquipmentItems.copy(team.id, equipment)
    {:ok, EquipmentBatchTree.load(team, Repo.get!(EquipmentBatch, batch.id))}
  rescue
    error -> read_error(error, __STACKTRACE__)
  end

  @doc "The team's groups, `{:ok, [%D4H.EquipmentGroup{}]}` or `{:error, %D4H.Error{}}`."
  def read_groups(team) do
    {:ok, team |> D4H.build_context_from_team() |> D4H.fetch_equipment_groups()}
  rescue
    error -> read_error(error, __STACKTRACE__)
  end

  defp read_error(%D4H.Error{} = error, _stacktrace), do: {:error, error}

  defp read_error(%Req.TransportError{} = error, _stacktrace),
    do: {:error, error |> Exception.message() |> D4H.Error.exception()}

  defp read_error(error, stacktrace), do: reraise(error, stacktrace)

  defp send_tree(team, user, batch, tree) do
    batch |> Ecto.Changeset.change(sent_at: DateTime.utc_now()) |> Repo.update!()

    send = %{
      team: team,
      user: user,
      tree: tree,
      setups: added(tree.setups),
      items: added(tree.drafts)
    }

    with {:ok, send} <- send_setups(send), do: send_items(send)
    send_photos(team, user, batch)
    refresh_after(team, batch)
    RunEquipmentBatch.finish!(batch)
  end

  defp added(steps),
    do: for(%{outcome: :added} = step <- steps, into: %{}, do: {step.id, step.d4h_id})

  defp send_setups(send) do
    send_each(EquipmentBatchTree.needed_setups(send.tree), send, :setups, &setup_row/2)
  end

  defp send_items(send) do
    open = send.tree |> EquipmentBatchTree.unsent() |> MapSet.new(& &1.id)
    drafts = send.tree |> EquipmentBatchTree.send_order() |> Enum.filter(&(&1.id in open))
    send_each(drafts, send, :items, &item_row/2)
  end

  defp send_each(steps, send, kind, row) do
    Enum.reduce_while(steps, {:ok, send}, fn step, {:ok, send} ->
      case SendBatchStep.call(send.team, send.user, step, row.(send, step)) do
        %{outcome: :added, d4h_id: id} -> {:cont, {:ok, put_in(send[kind][step.id], id)}}
        _stopped -> {:halt, :stopped}
      end
    end)
  end

  defp setup_row(_send, %{kind: :place} = setup),
    do: row(:create_equipment_place, %{"title" => setup.title})

  defp setup_row(_send, %{kind: :group} = setup),
    do: row(:create_equipment_group, %{"title" => setup.title})

  defp setup_row(send, %{kind: :category} = setup) do
    row(:create_equipment_kind, %{
      "title" => setup.title,
      "item_type" => setup.item_type,
      "d4h_group_id" => group_id(send, setup)
    })
  end

  defp row(action, new_value),
    do: %ChangeSetRow{action: action, old_value: %{}, new_value: new_value}

  defp group_id(_send, %{group_d4h_id: id}) when is_integer(id), do: id
  defp group_id(send, %{group_id: id}), do: Map.fetch!(send.setups, id)

  defp item_row(send, draft) do
    values = %EquipmentItemFormViewModel{
      title: draft.title,
      brand: draft.brand,
      model: draft.model,
      place: place(send, draft),
      barcode: draft.barcode,
      serial: draft.serial,
      expires_on: draft.expires_on,
      notes: draft.notes
    }

    row = SaveEquipmentItem.plan(nil, values, send.team.timezone, :d4h, kind(send, draft))
    %{row | new_value: Map.put(row.new_value, "quantity", draft.quantity)}
  end

  defp kind(send, draft) do
    case EquipmentBatchTree.category(send.tree, draft) do
      %{kind: %EquipmentKind{} = kind} ->
        kind

      %{setup: setup} ->
        %EquipmentKind{
          title: setup.title,
          d4h_kind_id: Map.fetch!(send.setups, setup.id),
          d4h_category_id: group_id(send, setup)
        }
    end
  end

  defp place(send, %{parent_id: id}) when is_integer(id),
    do: "Equipment:#{Map.fetch!(send.items, id)}"

  defp place(_send, %{parent_d4h_id: id}) when is_integer(id), do: "Equipment:#{id}"

  defp place(%{tree: tree} = send, _draft) do
    case EquipmentBatchTree.start_place(%{tree | setups: with_ids(send)}) do
      {:item, id} -> "Equipment:#{id}"
      {:place, id} -> "EquipmentLocation:#{id}"
    end
  end

  defp with_ids(send),
    do: Enum.map(send.tree.setups, &%{&1 | d4h_id: send.setups[&1.id] || &1.d4h_id})

  # The batch is read again: its items have their ids now, and only an item D4H has takes
  # a photo.
  defp send_photos(team, user, batch) do
    tree = EquipmentBatchTree.load(team, Repo.get!(EquipmentBatch, batch.id))

    for %{outcome: :added} = draft <- EquipmentBatchTree.send_order(tree),
        {%{outcome: :unsent} = photo, title, profile?} <- SendBatchStep.photos(draft),
        do: SendBatchStep.send_photo(team, user, photo, draft.d4h_id, title, profile?)
  end

  # What D4H has is saved already. A copy that can't be read now comes with the next sync.
  defp refresh_after(team, batch) do
    with {:error, error} <- refresh(team, batch),
         do: Logger.warning("Batch #{batch.id} was sent, not copied: #{Exception.message(error)}")
  end
end
