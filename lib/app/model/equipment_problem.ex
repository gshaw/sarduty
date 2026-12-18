defmodule App.Model.EquipmentProblem do
  use App, :model

  alias App.Accounts.User
  alias App.Adapter.FileStore
  alias App.Model.Check
  alias App.Model.Checklist
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentProblem
  alias App.Model.Team
  alias App.Repo

  # A fault a check found on an item (#407), as D4H keeps a repair: the line it was found
  # on, what's wrong, and the check that found it. It stays open until a team admin marks
  # it fixed or the item is retired. An item has one open problem a line, matched by
  # `line_key` (App.Model.Checklist.line_key/1), which a unique index holds. Its status
  # is D4H's, never a problem's. A contents check opens three more kinds on the container
  # (`kind/1`), keyed by an item rather than words (`key/1`): Missing, by `missing_item`;
  # Also here, by `found_item`, an item D4H has somewhere else; and Not in D4H, by its
  # name, with `found_title`, an optional `found_barcode`, and a photo under
  # `photo_token`.
  schema "equipment_problems" do
    belongs_to :team, Team
    belongs_to :equipment_item, EquipmentItem
    belongs_to :check, Check
    belongs_to :missing_item, EquipmentItem
    belongs_to :found_item, EquipmentItem
    field :line_text, :string
    field :line_key, :string
    field :note, :string, redact: true
    field :found_title, :string
    field :found_barcode, :string
    field :photo_token, :string
    field :closed_at, :utc_datetime_usec
    field :closed_as, Ecto.Enum, values: [:fixed, :retired, :moved, :added]
    belongs_to :closed_by_user, User
    timestamps(type: :utc_datetime_usec)
  end

  defmacrop inside(item, container) do
    quote do
      fragment(
        "coalesce(? = ?, false)",
        unquote(item).d4h_container_id,
        unquote(container).d4h_equipment_id
      )
    end
  end

  @doc "Which kind of problem: `:line`, `:missing`, `:also_here`, or `:not_in_d4h`."
  def kind(%{missing_item_id: id}) when is_integer(id), do: :missing
  def kind(%{found_item_id: id}) when is_integer(id), do: :also_here
  def kind(%{found_title: title}) when is_binary(title), do: :not_in_d4h
  def kind(_problem), do: :line

  @doc """
  What matches an answer to the problem: `{:item, id}` for a missing item, `{:found, id}`
  for one also here, `{:not_in_d4h, key}` by the name of one D4H doesn't have, or the
  line's key for a typed line.
  """
  def key(%{missing_item_id: id}) when is_integer(id), do: {:item, id}
  def key(%{found_item_id: id}) when is_integer(id), do: {:found, id}
  def key(%{found_title: title}) when is_binary(title), do: not_in_d4h_key(title)
  def key(%{line_key: key}), do: key

  @doc "A Not in D4H problem's key, from the name of what was found."
  def not_in_d4h_key(title), do: {:not_in_d4h, Checklist.line_key(title)}

  @doc ~s(The words a Not in D4H problem goes by, with the team's service: "Not in D4H: Pump bag".)
  def not_in_d4h_text(service_name, title), do: "Not in #{service_name}: #{title}"

  @doc "The key of a Not in D4H problem's photo, or nil with none."
  def photo_key(%EquipmentProblem{photo_token: nil}), do: nil

  def photo_key(%EquipmentProblem{team_id: team_id, photo_token: token}),
    do: FileStore.key(:teams, team_id, :problem_photo, token, "photo.jpg")

  @doc "The photo keys of the problems on `item_ids`, for deleting them with their items."
  def photo_keys(item_ids) do
    EquipmentProblem
    |> where([p], p.equipment_item_id in ^item_ids and not is_nil(p.photo_token))
    |> Repo.all()
    |> Enum.map(&photo_key/1)
  end

  @doc "The item's open problems, newest first, with the check that found each."
  def open_for_item(%EquipmentItem{} = item) do
    EquipmentProblem
    |> where([p], p.equipment_item_id == ^item.id and p.team_id == ^item.team_id)
    |> where([p], is_nil(p.closed_at))
    |> order_by([p], desc: p.inserted_at, desc: p.id)
    |> preload([:found_item, check: :member])
    |> Repo.all()
  end

  @doc "The team's open problems, newest first, with their item and the check that found each."
  def open_for_team(%Team{} = team) do
    EquipmentProblem
    |> where([p], p.team_id == ^team.id and is_nil(p.closed_at))
    |> order_by([p], desc: p.inserted_at, desc: p.id)
    |> preload([:equipment_item, :found_item, check: :member])
    |> Repo.all()
  end

  @doc "One of the team's problems, open or closed, with its item, or nil."
  def get(%Team{} = team, id) do
    EquipmentProblem
    |> Repo.get_by(id: id, team_id: team.id)
    |> Repo.preload([:equipment_item, check: :member])
  end

  @doc "Closes the item's open problems `as` `:fixed`, `:retired`, or `:added`, by `user`, at `now`."
  def close_open(%EquipmentItem{} = item, ids, as, user, now) do
    EquipmentProblem
    |> where([p], p.equipment_item_id == ^item.id and p.team_id == ^item.team_id)
    |> where([p], is_nil(p.closed_at))
    |> then(fn query -> if ids == :all, do: query, else: where(query, [p], p.id in ^ids) end)
    |> Repo.update_all(
      set: [closed_at: now, closed_as: as, closed_by_user_id: user && user.id, updated_at: now]
    )
  end

  @doc """
  Closes, as `:moved`, the team's open problems a sync settled (#1224): a Missing whose
  item the copy has outside its container now, and an Also here whose item the copy has
  inside it. D4H's API can't move an item, so a team admin moves it in D4H and the next
  sync lands here. The number closed. Postgres checks `closed_at` again on each row it
  locks, so a problem Mark fixed closes meanwhile stays fixed.
  """
  def close_moved(team_id, now) do
    {count, _} =
      EquipmentProblem
      |> where([p], p.id in subquery(moved_query(team_id, :missing_item_id)))
      |> or_where([p], p.id in subquery(moved_query(team_id, :found_item_id)))
      |> where([p], is_nil(p.closed_at))
      |> Repo.update_all(set: [closed_at: now, closed_as: :moved, updated_at: now])

    count
  end

  defp moved_query(team_id, :missing_item_id = field),
    do: team_id |> open_with_item(field) |> where([_p, c, i], not inside(i, c))

  defp moved_query(team_id, :found_item_id = field),
    do: team_id |> open_with_item(field) |> where([_p, c, i], inside(i, c))

  defp open_with_item(team_id, field) do
    from p in EquipmentProblem,
      join: c in EquipmentItem,
      on: c.id == p.equipment_item_id,
      join: i in EquipmentItem,
      on: i.id == field(p, ^field),
      where: p.team_id == ^team_id and is_nil(p.closed_at),
      select: p.id
  end
end
