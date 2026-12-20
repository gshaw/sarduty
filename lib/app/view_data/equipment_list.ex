defmodule App.ViewData.EquipmentList do
  @moduledoc """
  The equipment page's rows (#271), grouped by where things are. D4H nests items: a
  drawer sits in a truck, which sits in the yard. Each row's `place` is where its
  outermost item is (a D4H location, "With members", or "No location"), and `containers`
  is the items holding it, outermost first, such as SOUTH FRASER 2, then 02 DRAWER #1.

  A member is a place too, as in D4H (#490): the Where filter takes `"member-<id>"`, the
  member's local id, and keeps the rows `EquipmentItem.held_by/2` finds. `"retiring"`
  keeps what retiring members hold, from `EquipmentItem.holders/2` (#514). The page's
  groups keep one "With members".

  Pure: items in, rows out. Items need their `member` preloaded.
  """

  alias App.Model.EquipmentItem
  alias App.Operation.BuildGroupRulePreview
  alias Service.NameSort

  @with_members "With members"
  @no_location "No location"
  @retiring "retiring"
  @no_category "No category"

  # More than a screen or two of rows.
  @long 50

  @max_depth EquipmentItem.max_depth()

  # The page's stat switch. Who holds an item is the Where filter's "With members".
  def shows,
    do: [
      {"All", "all"},
      {"In service", "in-service"},
      {"Unserviceable", "unserviceable"},
      {"Lost", "lost"},
      {"Retired", "retired"}
    ]

  def show_values, do: Enum.map(shows(), &elem(&1, 1))

  @doc """
  A row per item:
  `%{item, place, place_id, location_id, containers, holder, holder_id, path}`.
  `place_id` and `location_id` are the local and D4H ids of the location `place` names,
  or nil.
  """
  def rows(items) do
    by_d4h_id = Map.new(items, &{&1.d4h_equipment_id, &1})
    Enum.map(items, &row(&1, by_d4h_id))
  end

  defp row(item, by_d4h_id) do
    chain = containers(item, by_d4h_id, [], 0)
    outermost = List.first(chain) || item

    %{
      item: item,
      place: place(outermost),
      place_id: if(is_nil(outermost.member_id), do: outermost.place_id),
      location_id: if(is_nil(outermost.member_id), do: outermost.d4h_location_id),
      containers: chain,
      holder: outermost.member && outermost.member.name,
      holder_id: outermost.member_id,
      path: path(item, chain)
    }
  end

  @doc "The items holding `item`, outermost first, from the team's items by D4H id."
  def containers(%EquipmentItem{} = item, by_d4h_id), do: containers(item, by_d4h_id, [], 0)

  defp containers(_item, _by_d4h_id, chain, @max_depth), do: chain

  defp containers(%EquipmentItem{d4h_container_id: nil}, _by_d4h_id, chain, _depth), do: chain

  defp containers(item, by_d4h_id, chain, depth) do
    case by_d4h_id[item.d4h_container_id] do
      nil -> chain
      container -> containers(container, by_d4h_id, [container | chain], depth + 1)
    end
  end

  defp place(%EquipmentItem{member_id: id}) when is_integer(id), do: @with_members
  defp place(%EquipmentItem{location_title: title}) when is_binary(title), do: title
  defp place(%EquipmentItem{}), do: @no_location

  @doc """
  Where a row's item is, outermost first, as `{text, record}`: its place or who holds it,
  then each item it's inside. `record` is what the text names, `{:place, id}`,
  `{:member, id}`, or `{:item, id}`, or nil for "No location", which only an item inside
  nothing has.
  """
  def where_parts(%{place: @no_location, containers: [_ | _]} = row), do: inside_parts(row)

  def where_parts(%{holder: nil, place_id: place_id} = row),
    do: [{row.place, place_id && {:place, place_id}} | inside_parts(row)]

  def where_parts(row), do: [{row.holder, {:member, row.holder_id}} | inside_parts(row)]

  @doc "The items a row's item is inside, as where_parts/1 gives them."
  def inside_parts(%{containers: containers}),
    do: Enum.map(containers, &{&1.title, {:item, &1.id}})

  @doc ~s(Where a row's item is in words: "Hall › Truck 1", or "With Sam Rivera › Kit 6".)
  def where(row) do
    row
    |> where_parts()
    |> Enum.map_join(" › ", fn
      {name, {:member, _id}} -> "With #{name}"
      {title, _record} -> title
    end)
  end

  @doc "Where one item is, as where/1 says it, read with the team's other items."
  def where_of(%EquipmentItem{} = item), do: item |> row_of() |> then(&(&1 && where(&1)))

  @doc "A row for one item, read with the team's other items, or nil once it's gone."
  def row_of(%EquipmentItem{} = item) do
    item.team_id
    |> EquipmentItem.get_all()
    |> rows()
    |> Enum.find(&(&1.item.id == item.id))
  end

  @doc """
  Where a row's item is, as a sentence: "Radio 4 is in Hall › Truck 1.", "Radio 4 is with
  Sam Rivera.", or "Radio 4 has no location."
  """
  def where_sentence(%{item: item} = row) do
    case {row, where(row)} do
      {_row, @no_location} -> "#{item.title} has no location."
      {%{holder: nil}, where} -> "#{item.title} is in #{where}."
      {_held, "With " <> where} -> "#{item.title} is with #{where}."
    end
  end

  @doc "The rows `show` and the search text `q` keep. `now` decides what expires soon."
  def filter(rows, show, q, now) do
    Enum.filter(rows, &(shown?(&1, show, now) and matches?(&1.item, q)))
  end

  # In service is what D4H calls operational, as on the item's form.
  defp shown?(%{item: item}, "in-service", _now), do: item.status == "operational"

  defp shown?(%{item: item}, status, _now) when status in ["unserviceable", "lost", "retired"],
    do: item.status == status

  defp shown?(_row, _all, _now), do: true

  @doc "The Expires filter's options: the window is the app's one (BuildGroupRulePreview)."
  def expires_options,
    do: [
      {"All", ""},
      {"Expired or within #{Service.Format.days(BuildGroupRulePreview.expiring_days())}", "soon"}
    ]

  @doc """
  The rows the Expires filter keeps: with "soon", those expired or expiring
  (BuildGroupRulePreview.expiry/2). A filter, not a tile: it cuts across every status.
  """
  def expiring(rows, "soon", now),
    do: Enum.filter(rows, &(BuildGroupRulePreview.expiry(&1.item.expires_at, now) != nil))

  def expiring(rows, _all, _now), do: rows

  defp matches?(_item, q) when q in [nil, ""], do: true

  defp matches?(item, q) do
    q = String.downcase(q)

    [item.title, EquipmentItem.model_label(item), item.brand, item.model]
    |> Enum.concat([item.barcode, item.serial, item.kind])
    |> Enum.any?(&contains?(&1, q))
  end

  @doc """
  The rows in `place` with `category`. An empty one keeps every row. A held place keeps
  the rows whose item ids are keys of `held`, so another team's member, or one who
  holds nothing, keeps none, like an unknown place.
  """
  def narrow(rows, place, category, held \\ %{}) do
    in_place? = in_place_fn(place, held)
    Enum.filter(rows, &(in_place?.(&1) and (category == "" or category(&1.item) == category)))
  end

  defp in_place_fn("", _held), do: fn _row -> true end

  defp in_place_fn(place, held) do
    if held_place?(place),
      do: &Map.has_key?(held, &1.item.id),
      else: &(&1.place == place)
  end

  @doc """
  Whether `place` is a member, or retiring members: items listed under who holds them,
  retired ones too, as a member's Equipment tab lists them.
  """
  def held_place?(@retiring), do: true
  def held_place?(place), do: member_id(place) != nil

  @doc "The member's id in a member place, `\"member-12\"`, or nil for any other place."
  def member_id("member-" <> id) do
    case Integer.parse(id) do
      {id, ""} -> id
      _other -> nil
    end
  end

  def member_id(_place), do: nil

  @doc "A member's place, for the Where filter: `\"member-12\"`."
  def member_place(member_id), do: "member-#{member_id}"

  @doc """
  The Where filter's choices, as `{label, value}`: the places in `rows`, in group order,
  with "With retiring members" after "With members" when `retiring?`, then each member
  who holds something, by name.
  """
  def place_options(rows, retiring? \\ false) do
    rows
    |> places()
    |> Enum.flat_map(fn
      @with_members when retiring? ->
        [{@with_members, @with_members}, {"With retiring members", @retiring}]

      place ->
        [{place, place}]
    end)
    |> Enum.concat(holders(rows))
  end

  defp holders(rows) do
    rows
    |> Enum.filter(& &1.holder_id)
    |> Enum.uniq_by(& &1.holder_id)
    |> Enum.sort_by(&{NameSort.key(&1.holder), &1.holder_id})
    |> Enum.map(&{"With #{&1.holder}", member_place(&1.holder_id)})
  end

  @doc """
  Whether the page's places open collapsed, each a title with its count: for a long list
  with no search or filter (`fields`, each "" when off). South Fraser's 1,136 items in one
  open list were too many to read (Andrew, 2026-10-11).
  """
  def collapsed?(rows, fields),
    do: length(rows) > @long and fields |> Map.values() |> Enum.all?(&(&1 == ""))

  defp places(rows) do
    rows
    |> Enum.map(& &1.place)
    |> Enum.uniq()
    |> Enum.sort_by(&place_key/1)
  end

  @doc "The categories in `rows` by name, then \"No category\"."
  def categories(rows) do
    rows
    |> Enum.map(&category(&1.item))
    |> Enum.uniq()
    |> Enum.sort_by(&{&1 == @no_category, NameSort.key(&1)})
  end

  @doc "An item's category: D4H's kind, or \"No category\"."
  def category(%EquipmentItem{kind: kind}) when kind in [nil, ""], do: @no_category
  def category(%EquipmentItem{kind: kind}), do: kind

  defp contains?(nil, _q), do: false
  defp contains?(text, q), do: text |> String.downcase() |> String.contains?(q)

  @doc """
  Rows grouped by place, as `{place, rows}`: D4H locations by name, then "With
  members", then "No location". In a place, each item's contents follow it.
  """
  def group(rows) do
    rows
    |> Enum.group_by(& &1.place)
    |> sort_groups()
  end

  @doc """
  A member place's rows, under the member's name: `held` maps an item's id to it, as
  narrow/4 takes it.
  """
  def group_held(rows, held) do
    rows
    |> Enum.group_by(&Map.fetch!(held, &1.item.id))
    |> Enum.sort_by(fn {name, _rows} -> NameSort.key(name) end)
    |> Enum.map(fn {name, rows} -> {name, Enum.sort_by(rows, &{&1.path, &1.item.id})} end)
  end

  @doc """
  The items a member holds, from `EquipmentItem.held_by/2`, as `%{item, containers}` with
  each kit's contents right after it. `containers` is the items holding it, as `rows/1`
  gives them, or none for one D4H locates with the member.
  """
  def held_rows(items) do
    by_d4h_id = Map.new(items, &{&1.d4h_equipment_id, &1})

    items
    |> Enum.map(&held_row(&1, containers(&1, by_d4h_id, [], 0)))
    |> Enum.sort_by(&{&1.path, &1.item.id})
    |> Enum.map(&Map.delete(&1, :path))
  end

  # `chain` is the items holding `item`, outermost first.
  defp held_row(item, chain),
    do: %{
      item: item,
      containers: chain,
      path: path(item, chain)
    }

  # Sorting by this puts each item's contents right after it: the items from the
  # outermost in, ending with `item`. The id keeps two kits with one title apart.
  defp path(item, chain) do
    [item | Enum.reverse(chain)]
    |> Enum.reverse()
    |> Enum.map(&{NameSort.key(&1.title), &1.id})
  end

  defp sort_groups(groups) do
    groups
    |> Enum.sort_by(fn {place, _rows} -> place_key(place) end)
    |> Enum.map(fn {place, rows} ->
      {place, Enum.sort_by(rows, &{NameSort.key(&1.holder), &1.path, &1.item.id})}
    end)
  end

  @doc "Whether `place` lists several members' items, a group per member: With members, and With retiring members."
  def by_holder?(place), do: place in [@with_members, @retiring]

  @doc """
  Rows as a group per member who holds them, by name, as `{member_id, name, rows}`, each
  kit's contents right after it.
  """
  def group_by_holder(rows) do
    rows
    |> Enum.group_by(&{&1.holder, &1.holder_id})
    |> Enum.sort_by(fn {{name, id}, _rows} -> {NameSort.key(name), id} end)
    |> Enum.map(fn {{name, id}, rows} ->
      {id, name, Enum.sort_by(rows, &{&1.path, &1.item.id})}
    end)
  end

  defp place_key(place), do: {place_order(place), NameSort.key(place), place}

  defp place_order(@with_members), do: 1
  defp place_order(@no_location), do: 2
  defp place_order(_location), do: 0
end
