defmodule App.Model.EquipmentItem do
  use App, :model

  import Service.Like, only: [like_any_case: 2]

  alias App.Field.TrimmedString
  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentPlace
  alias App.Model.Member
  alias App.Model.Team
  alias App.Repo
  alias Service.Like
  alias Service.NameSort

  # A copy of one D4H equipment item (#271). An item sits in one place: a D4H location
  # (the yard), inside another item (a truck's drawer), or with a member. D4H calls the
  # item's name its `ref`. `item_type` is D4H's type, lowercased: equipment, vehicle, or
  # supply. `kind` is D4H's kind title, such as "Rescue Truck". The brand, model, kind,
  # and retired reason ids are D4H's, for the team's lists of each (#1149).
  schema "equipment_items" do
    belongs_to :team, Team
    belongs_to :member, Member
    field :d4h_equipment_id, :integer
    field :title, TrimmedString
    field :item_type, :string
    field :kind, :string
    field :d4h_kind_id, :integer
    field :brand, :string
    field :d4h_brand_id, :integer
    field :model, :string
    field :d4h_model_id, :integer
    field :status, :string
    field :barcode, :string
    field :serial, :string
    field :d4h_location_id, :integer
    field :location_title, :string
    # The location's own row, for its page. Only get_all/1 reads it.
    field :place_id, :integer, virtual: true
    field :d4h_container_id, :integer
    field :expires_at, :utc_datetime
    field :notes, :string, redact: true
    field :retired_at, :utc_datetime
    field :d4h_retired_reason_id, :integer
    # D4H custom field values by D4H field id (#681): see App.Model.CustomField. Nil
    # until the first refresh after they were added copies them.
    field :custom_values, :map
    # D4H's costs, in whole cents (#950): the item's, or its kind's when the item has
    # none. Per km for a vehicle's distance, per hour, and per use.
    field :cost_per_km_cents, :integer
    field :cost_per_hour_cents, :integer
    field :cost_per_use_cents, :integer
    timestamps(type: :utc_datetime_usec)
  end

  @fields [
    :team_id,
    :member_id,
    :d4h_equipment_id,
    :title,
    :item_type,
    :kind,
    :d4h_kind_id,
    :brand,
    :d4h_brand_id,
    :model,
    :d4h_model_id,
    :status,
    :barcode,
    :serial,
    :d4h_location_id,
    :location_title,
    :d4h_container_id,
    :expires_at,
    :notes,
    :retired_at,
    :d4h_retired_reason_id,
    :custom_values,
    :cost_per_km_cents,
    :cost_per_hour_cents,
    :cost_per_use_cents
  ]

  def fields, do: @fields

  def build_changeset(data, params \\ %{}) do
    data
    |> cast(params, @fields)
    |> validate_required([:team_id, :d4h_equipment_id, :title, :item_type, :status])
  end

  def find!(%Team{} = team, id), do: Repo.get_by!(EquipmentItem, id: id, team_id: team.id)

  def get(%Team{} = team, id), do: Repo.get_by(EquipmentItem, id: id, team_id: team.id)

  @doc "Every item of the team, by title. Retired items too: their history still counts."
  def get_all(team_id) do
    EquipmentItem
    |> where([i], i.team_id == ^team_id)
    |> join(:left, [i], p in EquipmentPlace,
      on: p.team_id == i.team_id and p.d4h_location_id == i.d4h_location_id
    )
    |> select_merge([i, p], %{place_id: p.id})
    |> preload(:member)
    |> Repo.all()
    |> NameSort.by_title()
  end

  # Deeper than any real nesting. It stops a loop if D4H ever puts two items in each other.
  @max_depth 10

  @doc "How deep a chain of items is followed, here and in `App.ViewData.EquipmentList`."
  def max_depth, do: @max_depth

  @doc """
  The items inside `item` at any depth, from `items`, the team's: what a retire moves out
  to the team (#1149).
  """
  def inside(items, %EquipmentItem{} = item) do
    children = Enum.group_by(items, & &1.d4h_container_id)
    inside(children, [item], MapSet.new([item.d4h_equipment_id]), [])
  end

  defp inside(_children, [], _seen, found), do: found

  defp inside(children, level, seen, found) do
    next =
      level
      |> Enum.flat_map(&Map.get(children, &1.d4h_equipment_id, []))
      |> Enum.reject(&MapSet.member?(seen, &1.d4h_equipment_id))

    inside(
      children,
      next,
      MapSet.union(seen, MapSet.new(next, & &1.d4h_equipment_id)),
      found ++ next
    )
  end

  @doc """
  What the copy locates directly inside `item`, In service or Unserviceable, A to Z,
  never deeper. A contents check lists these, and so does a batch (#1224).
  """
  def contents(%EquipmentItem{} = item) do
    item.team_id
    |> located_query()
    |> where([i], i.d4h_container_id == ^item.d4h_equipment_id and i.id != ^item.id)
    |> Repo.all()
    |> NameSort.by_title()
  end

  @doc "What the copy locates at a place and in no item, by the rule contents/1 has."
  def contents_at(%EquipmentPlace{} = place) do
    place.team_id
    |> located_query()
    |> where([i], i.d4h_location_id == ^place.d4h_location_id)
    |> Repo.all()
  end

  defp located_query(team_id) do
    from i in EquipmentItem,
      where: i.team_id == ^team_id and i.status in ["operational", "unserviceable"],
      order_by: [asc: i.title, asc: i.id]
  end

  @doc "The item the copy has `item` directly inside, or nil."
  def container(%EquipmentItem{d4h_container_id: nil}), do: nil

  def container(%EquipmentItem{team_id: team_id, d4h_container_id: id}),
    do: Repo.get_by(EquipmentItem, team_id: team_id, d4h_equipment_id: id)

  @doc "Whether the copy has `item` inside `container` at any depth, down to 10 levels."
  def within?(%EquipmentItem{} = item, %EquipmentItem{} = container),
    do: within?(item, container, @max_depth)

  defp within?(_item, _container, 0), do: false
  defp within?(%EquipmentItem{d4h_container_id: nil}, _container, _depth), do: false

  defp within?(%EquipmentItem{d4h_container_id: id}, %EquipmentItem{d4h_equipment_id: id}, _),
    do: true

  defp within?(item, container, depth) do
    case container(item) do
      nil -> false
      parent -> within?(parent, container, depth - 1)
    end
  end

  @doc """
  How many items the copy locates directly inside each of `items`, In service or
  Unserviceable, by item id. An item with nothing inside is left out.
  """
  def inside_counts([]), do: %{}

  def inside_counts([%EquipmentItem{team_id: team_id} | _rest] = items) do
    by_d4h_id = Map.new(items, &{&1.d4h_equipment_id, &1.id})

    team_id
    |> inside_counts_query(Map.keys(by_d4h_id))
    |> Repo.all()
    |> Map.new(fn {d4h_id, count} -> {by_d4h_id[d4h_id], count} end)
  end

  defp inside_counts_query(team_id, d4h_ids) do
    from i in EquipmentItem,
      where: i.team_id == ^team_id and i.d4h_container_id in ^d4h_ids,
      where: i.status in ["operational", "unserviceable"],
      group_by: i.d4h_container_id,
      select: {i.d4h_container_id, count(i.id)}
  end

  @doc """
  The items a member holds, by title (#490): those D4H locates with the member, and
  whatever sits inside them, down to 10 levels. Retired items too: D4H still has them
  with the member, and the team may want them back. One recursive query,
  scoped by the team at every step. The member page, Your membership, and Equipment's
  member place all read this, so they always agree.
  """
  def held_by(%Team{} = team, %Member{} = member) do
    EquipmentItem
    |> recursive_ctes(true)
    |> with_cte("held", as: ^union(held_directly(team, member), ^held_inside(team)))
    |> where([i], i.id in subquery(from h in "held", select: h.id))
    |> where([i], i.team_id == ^team.id)
    |> Repo.all()
    |> NameSort.by_title()
  end

  @doc """
  How many items each member in `member_ids_query` holds, counted as held_by/2 counts
  them, in one query for many members (#514). `%{member_id => count}`, without the
  members who hold nothing.
  """
  def held_counts(%Team{} = team, member_ids_query) do
    team
    |> held_by_members(member_ids_query)
    |> group_by([h], h.member_id)
    |> select([h], {h.member_id, count(h.id, :distinct)})
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  The items the members in `member_ids_query` hold, counted as held_counts/2 counts them:
  `%{item_id => member_id}`. Equipment's "With retiring members" reads this.
  """
  def holders(%Team{} = team, member_ids_query) do
    team
    |> held_by_members(member_ids_query)
    |> distinct(true)
    |> select([h], {h.id, h.member_id})
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  The ids of the team's members who hold anything, as a query: what held_counts/2 counts
  starts from an item D4H locates with the member, retired items too.
  """
  def holder_ids_query(%Team{} = team) do
    from i in EquipmentItem,
      where: i.team_id == ^team.id and not is_nil(i.member_id),
      distinct: true,
      select: i.member_id
  end

  defp held_by_members(team, member_ids_query) do
    held = union(held_roots(team, member_ids_query), ^held_inside_by_member(team))

    "held"
    |> from()
    |> recursive_ctes(true)
    |> with_cte("held", as: ^held)
  end

  # The items each member holds directly, at depth 0, with the member.
  defp held_roots(team, member_ids_query) do
    from i in EquipmentItem,
      where: i.team_id == ^team.id and i.member_id in subquery(member_ids_query),
      select: %{
        id: i.id,
        d4h_equipment_id: i.d4h_equipment_id,
        member_id: i.member_id,
        depth: fragment("0")
      }
  end

  # held_inside/1, carrying the member who holds the kit.
  defp held_inside_by_member(team) do
    from i in EquipmentItem,
      join: h in "held",
      on: i.d4h_container_id == h.d4h_equipment_id,
      where: i.team_id == ^team.id and h.depth < @max_depth,
      select: %{
        id: i.id,
        d4h_equipment_id: i.d4h_equipment_id,
        member_id: h.member_id,
        depth: h.depth + 1
      }
  end

  # The member's own items, at depth 0.
  defp held_directly(team, member) do
    from i in EquipmentItem,
      where: i.team_id == ^team.id and i.member_id == ^member.id,
      select: %{id: i.id, d4h_equipment_id: i.d4h_equipment_id, depth: fragment("0")}
  end

  # The team's items inside one already found, one level deeper.
  defp held_inside(team) do
    from i in EquipmentItem,
      join: h in "held",
      on: i.d4h_container_id == h.d4h_equipment_id,
      where: i.team_id == ^team.id and h.depth < @max_depth,
      select: %{id: i.id, d4h_equipment_id: i.d4h_equipment_id, depth: h.depth + 1}
  end

  # D4H's statuses with the words people read (#1014). D4H's operational is In service,
  # the glossary's word.
  @statuses [
    {"In service", "operational"},
    {"Unserviceable", "unserviceable"},
    {"Lost", "lost"},
    {"Retired", "retired"}
  ]

  @doc "The statuses, as `{label, value}`, in the order forms list them."
  def statuses, do: @statuses

  @doc """
  A status as people read it: "In service" for D4H's operational. Every page that names
  an item's status calls this. A word D4H adds later is capitalized.
  """
  def status_label(status) when is_binary(status) do
    Enum.find_value(@statuses, fn {label, value} -> value == status && label end) ||
      status |> String.replace("_", " ") |> String.capitalize()
  end

  @doc """
  Whether a person can add the item to an activity or a template, and search ranks it
  first: any but retired and lost ones, so unserviceable too. Not "in service", which is
  D4H's operational alone (status_label/1).
  """
  def usable?(%{status: status}), do: status not in ["retired", "lost"]

  @doc "The model as the Equipment tables show it, brand first: \"Motorola APX 900\"."
  def model_label(%{model: model}) when model in [nil, ""], do: nil
  def model_label(%{brand: brand, model: model}) when brand in [nil, ""], do: model
  def model_label(%{brand: brand, model: model}), do: "#{brand} #{model}"

  @doc """
  Whether two brand or model names are the same one. Records and D4H find them ignoring
  case, so "motorola" is Motorola.
  """
  def same_name?(a, b) when is_binary(a) and is_binary(b),
    do: String.downcase(a) == String.downcase(b)

  def same_name?(a, b), do: a == b

  @doc "Whether D4H takes hours for a usage of the item. Vehicles take km, supplies a count."
  def takes_hours?(%EquipmentItem{item_type: "equipment"}), do: true
  def takes_hours?(%EquipmentItem{}), do: false

  @doc "Whether D4H takes km for a usage of the item: only vehicles."
  def takes_km?(%EquipmentItem{item_type: "vehicle"}), do: true
  def takes_km?(%EquipmentItem{}), do: false

  @doc """
  The item a scanned barcode names, ignoring case and spaces at the ends, or nil. A
  barcode match comes before a serial one. Retired and lost items count too, so a page
  can say why one cannot be added.
  """
  def find_by_code(team_id, code) do
    case code_key(code) do
      "" ->
        nil

      key ->
        codes = code_forms(key)

        EquipmentItem
        |> where([i], i.team_id == ^team_id)
        |> where(
          [i],
          fragment("lower(trim(?))", i.barcode) in ^codes or
            fragment("lower(trim(?))", i.serial) in ^codes
        )
        |> order_by([i],
          desc_nulls_last: fragment("lower(trim(?))", i.barcode) in ^codes,
          asc: i.status in ["retired", "lost"],
          asc: i.id
        )
        |> limit(1)
        |> Repo.one()
    end
  end

  # The reader gives a UPC-A as its 13-digit EAN, with a 0 in front, and either can be
  # what someone typed, so each finds the other.
  defp code_forms(key) do
    cond do
      not String.match?(key, ~r/\A\d+\z/) -> [key]
      byte_size(key) == 12 -> [key, "0" <> key]
      byte_size(key) == 13 and String.starts_with?(key, "0") -> [key, binary_slice(key, 1..-1//1)]
      true -> [key]
    end
  end

  @doc """
  A code as a scan matches it: lowercase, without spaces at the ends. "" for none. A
  label's key (EquipmentLabel) is this too, so a reserved code and an item's barcode
  meet.
  """
  def code_key(code), do: (code || "") |> String.trim() |> String.downcase()

  @doc "One key for every form of a code `claim_code/3` takes as the same, a UPC as 12 digits."
  def claim_key(code), do: code |> code_key() |> code_forms() |> Enum.min_by(&byte_size/1)

  @doc """
  Whether `code` can be `item`'s barcode (#1224), or a new item's when `item` is nil:
  `:ok`, or `{:taken, holder}` when another of the team's items, of any status, or a
  draft in one of its batches that D4H doesn't have yet, has it, ignoring case and spaces
  at the ends. A free or reserved code is ok, since a label is printed to go on an item,
  and so is the item's own. `item` is an item or a batch's draft. Every way of giving
  either a barcode asks this, with `code_taken_text/1` for what to say.
  """
  def claim_code(team_id, code, item \\ nil) do
    case code_holders(team_id, code, item) do
      [] -> :ok
      [holder | _rest] -> {:taken, holder}
    end
  end

  @doc """
  Everything that stops `claim_code/3` giving `item` the code, items before a draft and
  those in use before the lost and retired. D4H can give 2 items one barcode.
  """
  def code_holders(team_id, code, item \\ nil) do
    case code_key(code) do
      "" -> []
      key -> item_holders(team_id, key, item) ++ draft_holders(team_id, key, item)
    end
  end

  defp item_holders(team_id, key, item) do
    EquipmentItem
    |> where([i], i.team_id == ^team_id)
    |> where([i], fragment("lower(trim(?))", i.barcode) in ^code_forms(key))
    |> then(fn query ->
      if is_struct(item, EquipmentItem), do: where(query, [i], i.id != ^item.id), else: query
    end)
    |> order_by([i], asc: i.status in ["retired", "lost"], asc: i.id)
    |> Repo.all()
  end

  defp draft_holders(team_id, key, item) do
    except = if is_struct(item, EquipmentBatchItem), do: item
    team_id |> EquipmentBatchItem.holding(claim_key(key), except) |> List.wrap()
  end

  @doc """
  What a form says when `claim_code/3` finds the code on `holder`. A draft isn't named:
  it may be in a batch the person isn't in.
  """
  def code_taken_text(%EquipmentItem{title: title}), do: "#{title} has this barcode."
  def code_taken_text(%EquipmentBatchItem{}), do: "This barcode is already in use."

  @doc """
  Up to `limit` in-service items whose title, barcode, or serial contains `text`, by
  title. Blank text finds nothing.
  """
  def search(team_id, text, limit \\ 20) do
    case String.trim(text || "") do
      "" ->
        []

      text ->
        # A % or _ typed in only widens the search.
        pattern = "%#{Like.wildcards(text)}%"

        EquipmentItem
        |> where([i], i.team_id == ^team_id and i.status not in ["retired", "lost"])
        |> where(
          [i],
          like_any_case(i.title, ^pattern) or like_any_case(i.barcode, ^pattern) or
            like_any_case(i.serial, ^pattern)
        )
        |> Repo.all()
        |> NameSort.by_title()
        |> Enum.take(limit)
    end
  end
end
