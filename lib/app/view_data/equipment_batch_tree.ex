defmodule App.ViewData.EquipmentBatchTree do
  @moduledoc """
  A batch's drafts (#1224), where each is, and what has to be put right before they go to
  D4H. `load/2` reads the batch and the team's copy; the rest works from what it read.

  A place in a batch is `:start`, `{:draft, id}`, or `{:item, d4h_id}` for an item the
  team has inside the start. Drafts know their parent, so a moved one takes everything
  inside it along and no path is kept anywhere. A draft whose parent is gone from the
  copy, or that is inside itself, has no path, and stops the send until it's moved.

  Where an item the team has is, and what's in it, is the copy's to say:
  EquipmentList.where_of/1, EquipmentItem.contents/1, and EquipmentItem.inside/2.
  """

  alias App.Adapter.D4H
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentBatchSetup
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentKind
  alias App.Model.EquipmentPlace
  alias App.Model.Team
  alias App.Repo
  alias App.ViewData.EquipmentList
  alias App.ViewModel.EquipmentItemFormViewModel

  defstruct [
    :team,
    :batch,
    :start_item,
    :start_place,
    :outer,
    outer_depth: 0,
    drafts: [],
    drafts_by_id: %{},
    setups: [],
    setups_by_id: %{},
    flags: [],
    kinds: [],
    kinds_by_id: %{},
    copy: %{},
    within: []
  ]

  def load(%Team{} = team, %EquipmentBatch{team_id: team_id} = batch) when team_id == team.id do
    batch = Repo.preload(batch, [:setups, :flags, items: [:photos, :user]], force: true)
    items = EquipmentItem.get_all(team.id)
    kinds = EquipmentKind.get_all(team)

    %__MODULE__{
      team: team,
      batch: batch,
      drafts: batch.items,
      drafts_by_id: Map.new(batch.items, &{&1.id, &1}),
      setups: batch.setups,
      setups_by_id: Map.new(batch.setups, &{&1.id, &1}),
      flags: batch.flags,
      kinds: kinds,
      kinds_by_id: Map.new(kinds, &{&1.d4h_kind_id, &1}),
      copy: Map.new(items, &{&1.d4h_equipment_id, &1})
    }
    |> put_start(items)
    |> without_added()
  end

  # An item D4H has from this batch is its draft here, never an item it already had.
  defp without_added(tree) do
    added = added_ids(tree)
    %{tree | within: Enum.reject(tree.within, &(&1.d4h_equipment_id in added))}
  end

  defp added_ids(tree), do: for(%{d4h_id: id} when is_integer(id) <- tree.drafts, do: id)

  defp put_start(%{batch: %{start_kind: :item, start_d4h_id: id}} = tree, items) do
    case tree.copy[id] do
      nil ->
        tree

      item ->
        %{
          tree
          | start_item: item,
            outer: EquipmentList.where_of(item),
            outer_depth: length(EquipmentList.containers(item, tree.copy)) + 1,
            within: EquipmentItem.inside(items, item)
        }
    end
  end

  defp put_start(%{batch: %{start_kind: :place, start_d4h_id: id}} = tree, items) do
    at = Enum.filter(items, &(&1.d4h_location_id == id))
    inside = Enum.flat_map(at, &EquipmentItem.inside(items, &1))
    %{tree | start_place: EquipmentPlace.get_by_d4h_id(tree.team, id), within: at ++ inside}
  end

  defp put_start(tree, _items), do: tree

  @doc "Whether the batch's start is still there, or is a place it adds."
  def start?(%{batch: %{start_kind: :new_place}}), do: true
  def start?(tree), do: tree.start_item != nil or tree.start_place != nil

  def start_title(%{start_item: %EquipmentItem{title: title}}), do: title
  def start_title(%{start_place: %EquipmentPlace{title: title}}), do: title
  def start_title(%{batch: batch}), do: batch.start_title

  def draft(tree, id), do: tree.drafts_by_id[id]

  @doc "Whether the batch has `place`, with a path to its start."
  def place?(tree, place), do: match?({:ok, _chain}, chain(tree, place))

  def title(tree, :start), do: start_title(tree)
  def title(tree, {:draft, id}), do: tree.drafts_by_id[id].title
  def title(tree, {:item, d4h_id}), do: tree.copy[d4h_id].title

  @doc "The place `place` is directly in, or nil for the start and one that's gone."
  def parent(_tree, :start), do: nil

  def parent(tree, {:draft, id}) do
    with %EquipmentBatchItem{} = draft <- tree.drafts_by_id[id],
         do: start_if_start(tree, EquipmentBatchItem.place(draft))
  end

  def parent(tree, {:item, d4h_id}) do
    with %EquipmentItem{} = item <- Enum.find(tree.within, &(&1.d4h_equipment_id == d4h_id)) do
      if item.d4h_container_id,
        do: start_if_start(tree, {:item, item.d4h_container_id}),
        else: :start
    end
  end

  defp start_if_start(%{start_item: %{d4h_equipment_id: id}}, {:item, id}), do: :start
  defp start_if_start(_tree, place), do: place

  @doc """
  The places from the start to `place`, in order, or `:error` for a place that isn't in
  the batch: its parent is gone, or it's inside itself.
  """
  def chain(tree, place), do: chain(tree, place, [])

  defp chain(_tree, :start, found), do: {:ok, [:start | found]}

  defp chain(tree, place, found) do
    case place not in found && parent(tree, place) do
      up when up in [nil, false] -> :error
      up -> chain(tree, up, [place | found])
    end
  end

  @doc "How many items hold what goes in `place`, those outside the start too."
  def depth(tree, place) do
    {:ok, chain} = chain(tree, place)
    tree.outer_depth + length(chain) - 1
  end

  @doc "The whole way to `place`, the place itself last: \"Hall › Truck 2 › L1\"."
  def path_text(tree, place) do
    case chain(tree, place) do
      {:ok, chain} -> Enum.map_join(chain, " › ", &path_title(tree, &1))
      :error -> nil
    end
  end

  defp path_title(%{start_item: %{}, outer: outer} = tree, :start) when is_binary(outer),
    do: "#{outer} › #{start_title(tree)}"

  defp path_title(tree, place), do: title(tree, place)

  @doc "The drafts directly in `place`, in the order they were added."
  def children(tree, place),
    do: Enum.filter(tree.drafts, &(parent(tree, {:draft, &1.id}) == place))

  @doc "What the copy has directly in `place`, which the batch never changes."
  def existing(tree, place) do
    added = added_ids(tree)
    tree |> contents(place) |> Enum.reject(&(&1.d4h_equipment_id in added))
  end

  defp contents(%{start_item: %EquipmentItem{} = item}, :start), do: EquipmentItem.contents(item)

  defp contents(%{start_place: %EquipmentPlace{} = place}, :start),
    do: EquipmentItem.contents_at(place)

  defp contents(tree, {:item, d4h_id}), do: EquipmentItem.contents(tree.copy[d4h_id])
  defp contents(_tree, _place), do: []

  @doc "Every draft inside draft `id`, at any depth, nearest first."
  def inside(tree, id), do: inside(tree, [id], MapSet.new([id]), [])

  defp inside(_tree, [], _seen, found), do: found

  defp inside(tree, ids, seen, found) do
    next = Enum.filter(tree.drafts, &(&1.parent_id in ids and &1.id not in seen))
    next_ids = Enum.map(next, & &1.id)
    inside(tree, next_ids, MapSet.union(seen, MapSet.new(next_ids)), found ++ next)
  end

  defp height(tree, id) do
    case Enum.filter(tree.drafts, &(&1.parent_id == id)) do
      [] -> 0
      children -> 1 + (children |> Enum.map(&height(tree, &1.id)) |> Enum.max())
    end
  end

  @doc """
  Whether an item can go in `place`, with `draft` and everything inside it when one is
  given. `:ok`, or `{:error, text}`: the place is gone, or is `draft` itself or inside it,
  or counts more than one item, or is one D4H hasn't answered for, or is deeper than
  SAR Duty can read back.
  """
  def takes(tree, place, draft \\ nil) do
    cond do
      not start?(tree) or not place?(tree, place) ->
        {:error, "That place is gone. Choose another."}

      draft != nil and moves_into_itself?(tree, place, draft) ->
        {:error, "An item can't go inside itself."}

      too_deep?(tree, place, draft) ->
        {:error, "Items can only be #{EquipmentItem.max_depth()} deep. Choose another place."}

      true ->
        holds(tree, place)
    end
  end

  defp too_deep?(tree, place, draft) do
    below = if draft, do: height(tree, draft.id), else: 0
    depth(tree, place) + below > EquipmentItem.max_depth()
  end

  defp holds(tree, {:draft, id}) do
    case tree.drafts_by_id[id] do
      %{quantity: quantity} when quantity > 1 ->
        {:error, "An item with a quantity above 1 can't hold others."}

      %{outcome: outcome} when outcome in [:sending, :unknown] ->
        {:error, "Find this item in #{service(tree)} first."}

      draft ->
        if gone?(tree, draft),
          do: {:error, "That place is gone. Choose another."},
          else: :ok
    end
  end

  defp holds(_tree, _place), do: :ok

  # An item the batch added that the copy doesn't have now: someone deleted it since, so
  # nothing goes in it.
  defp gone?(tree, %{outcome: :added, d4h_id: id}), do: not is_map_key(tree.copy, id)
  defp gone?(_tree, _draft), do: false

  defp in_gone?(tree, %{parent_id: id}) when is_integer(id), do: gone?(tree, draft(tree, id))
  defp in_gone?(_tree, _draft), do: false

  defp moves_into_itself?(tree, place, draft) do
    {:ok, chain} = chain(tree, place)
    {:draft, draft.id} in chain
  end

  defp service(tree), do: D4H.service_name(tree.team)

  @doc "Every place `draft` can move to, as `{path, place}`, the start first."
  def move_places(tree, %EquipmentBatchItem{} = draft) do
    drafts = tree |> walk() |> Enum.map(&{:draft, &1.draft.id})
    items = Enum.map(tree.within, &{:item, &1.d4h_equipment_id})
    now_in = parent(tree, {:draft, draft.id})

    for place <- [:start | drafts] ++ items,
        place != now_in and takes(tree, place, draft) == :ok,
        do: {path_text(tree, place), place}
  end

  @doc """
  The drafts as the review lists them, each followed by what's inside it:
  `%{draft:, level:, path:}`, `path` the place it's in. One with no path comes last, at
  level 0 with a nil path.
  """
  def walk(tree) do
    found = Enum.flat_map([:start | existing_with_drafts(tree)], &walk(tree, &1, 0))
    seen = MapSet.new(found, & &1.draft.id)
    lost = Enum.reject(tree.drafts, &(&1.id in seen))
    found ++ Enum.map(lost, &%{draft: &1, level: 0, path: nil})
  end

  defp existing_with_drafts(tree) do
    tree.drafts
    |> Enum.filter(& &1.parent_d4h_id)
    |> Enum.map(&{:item, &1.parent_d4h_id})
    |> Enum.uniq()
    |> Enum.filter(&(parent(tree, &1) != nil and place?(tree, &1)))
  end

  defp walk(tree, place, level) do
    tree
    |> children(place)
    |> Enum.flat_map(fn draft ->
      [
        %{draft: draft, level: level, path: path_text(tree, place)}
        | walk(tree, {:draft, draft.id}, level + 1)
      ]
    end)
  end

  @doc "The drafts in the order they're sent: a parent always before what's inside it."
  def send_order(tree), do: tree |> walk() |> Enum.sort_by(& &1.level) |> Enum.map(& &1.draft)

  @doc "The drafts a send would add now: those D4H doesn't have and wasn't asked for."
  def unsent(tree), do: Enum.filter(tree.drafts, &EquipmentBatchItem.open?/1)

  def photos(tree), do: Enum.flat_map(tree.drafts, & &1.photos)

  @doc "The photos a send would add now, with their items."
  def unsent_photos(tree) do
    for draft <- unsent(tree), photo <- draft.photos, photo.state != :refused, do: photo
  end

  @doc """
  A draft's category, D4H's or one the batch adds: `%{title:, item_type:, setup:, kind:}`,
  or nil when it has none or D4H has lost it.
  """
  def category(tree, %{category_id: id}) when is_integer(id) do
    with %EquipmentBatchSetup{} = setup <- tree.setups_by_id[id],
         do: %{title: setup.title, item_type: setup.item_type, setup: setup, kind: nil}
  end

  def category(tree, %{d4h_kind_id: id}) when is_integer(id) do
    with %EquipmentKind{} = kind <- tree.kinds_by_id[id],
         do: %{title: kind.title, item_type: kind.item_type, setup: nil, kind: kind}
  end

  def category(_tree, _draft), do: nil

  @doc ~s(A draft's name with its count above 1: "AA batteries × 24".)
  def counted_title(%{title: title, quantity: quantity}) when quantity > 1,
    do: "#{title} × #{quantity}"

  def counted_title(%{title: title}), do: title

  @doc """
  Where the batch starts in D4H: `{:place, d4h_location_id}` or `{:item, d4h_id}`, the
  id nil for a place D4H doesn't have yet.
  """
  def start_place(%{batch: %{start_kind: :new_place}} = tree) do
    place = Enum.find(tree.setups, &(&1.kind == :place))
    {:place, place && place.d4h_id}
  end

  def start_place(%{batch: batch}), do: {batch.start_kind, batch.start_d4h_id}

  @doc "Draft `draft`'s parent in D4H, as start_place/1 gives it, its id nil for one unsent."
  def d4h_place(tree, %EquipmentBatchItem{} = draft) do
    case EquipmentBatchItem.place(draft) do
      :start -> start_place(tree)
      {:draft, id} -> {:item, draft(tree, id).d4h_id}
      {:item, id} -> {:item, id}
    end
  end

  @doc """
  The setups a send adds before its items, in order: the new place, then each group and
  category its unsent items need and D4H doesn't have yet.
  """
  def needed_setups(tree) do
    unsent = unsent(tree)
    categories = for d <- unsent, setup = tree.setups_by_id[d.category_id], uniq: true, do: setup
    groups = for c <- categories, g = tree.setups_by_id[c.group_id], uniq: true, do: g
    place = if unsent == [], do: [], else: Enum.filter(tree.setups, &(&1.kind == :place))

    Enum.filter(place ++ groups ++ categories, &(&1.outcome != :added))
  end

  @doc """
  What stops the batch going to D4H: `%{batch: [text], drafts: %{id => [text]}}`, from the
  copy as it is now. `clear?/1` says there's nothing.
  """
  def problems(tree) do
    drafts =
      for draft <- tree.drafts,
          texts = draft_problems(tree, draft),
          texts != [],
          into: %{},
          do: {draft.id, texts}

    %{batch: batch_problems(tree), drafts: drafts}
  end

  def clear?(%{batch: batch, drafts: drafts}), do: batch == [] and drafts == %{}

  defp batch_problems(tree) do
    List.flatten([
      if(unsent(tree) == [], do: "Add an item first.", else: []),
      if(start?(tree), do: [], else: "#{tree.batch.start_title} is gone from your equipment."),
      Enum.flat_map(needed_setups(tree), &setup_problems(tree, &1))
    ])
  end

  defp setup_problems(tree, %{outcome: outcome, title: title})
       when outcome in [:sending, :unknown],
       do: ["Find #{title} in #{service(tree)} first."]

  defp setup_problems(tree, %{kind: :category} = setup) do
    taken? = Enum.any?(tree.kinds, &(EquipmentBatchSetup.title_key(&1.title) == setup.title_key))

    cond do
      taken? ->
        ["#{setup.title} is a category now. Choose it from the list."]

      setup.group_id == nil and setup.group_d4h_id == nil ->
        ["Choose a group for #{setup.title}."]

      true ->
        []
    end
  end

  defp setup_problems(_tree, _setup), do: []

  defp draft_problems(_tree, %{outcome: :added}), do: []

  defp draft_problems(tree, %{outcome: outcome}) when outcome in [:sending, :unknown],
    do: ["Find it in #{service(tree)} first."]

  defp draft_problems(tree, draft) do
    category = category(tree, draft)

    Enum.filter(
      [
        category == nil && "Choose a category.",
        EquipmentItem.claim_code(tree.team.id, draft.barcode, draft) != :ok &&
          "This barcode is already in use.",
        (not place?(tree, {:draft, draft.id}) or in_gone?(tree, draft)) &&
          "Its place is gone. Move it.",
        (draft.model != nil and draft.brand == nil) && "Enter the model's brand.",
        Enum.any?(draft.photos, &(&1.state == :checking)) &&
          "A photo is still being checked for viruses."
        | count_problems(tree, draft, category)
      ],
      &is_binary/1
    )
  end

  defp count_problems(_tree, %{quantity: 1}, _category), do: []

  defp count_problems(tree, draft, category) do
    [
      (category != nil and category.item_type != "supply") &&
        "A quantity above 1 needs a Supply category.",
      (draft.barcode || draft.serial) &&
        "An item with a quantity above 1 has no barcode or serial number.",
      Enum.any?(tree.drafts, &(&1.parent_id == draft.id)) &&
        "An item with a quantity above 1 can't hold others."
    ]
  end

  @doc """
  What a review showed that only the copy holds, as one number: the start and each place
  drafts are in, and each category's name, type, and group. A send whose fresh copy gives
  another sends nothing. The drafts themselves are the batch's `version`.
  """
  def fingerprint(tree) do
    places =
      for draft <- unsent(tree), draft.parent_d4h_id != nil, uniq: true do
        {draft.parent_d4h_id, path_text(tree, {:item, draft.parent_d4h_id})}
      end

    kinds =
      for draft <- unsent(tree), kind = tree.kinds_by_id[draft.d4h_kind_id], uniq: true do
        {kind.d4h_kind_id, kind.title, kind.item_type, kind.d4h_category_id}
      end

    :erlang.phash2({start?(tree), path_text(tree, :start), Enum.sort(places), Enum.sort(kinds)})
  end

  @doc "The form types a new category can have, Equipment, Vehicle, or Supply."
  def types, do: EquipmentItemFormViewModel.types()
end
