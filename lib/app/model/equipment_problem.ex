defmodule App.Model.EquipmentProblem do
  use App, :model

  alias App.Accounts.User
  alias App.Model.Check
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentProblem
  alias App.Model.Team
  alias App.Repo

  # A fault a check found on an item (#407), as D4H keeps a repair: the line it was found
  # on, what's wrong, and the check that found it. It stays open until a team admin marks
  # it fixed or the item is retired. An item has one open problem a line, matched by
  # `line_key` (App.Model.Checklist.line_key/1), which a unique index holds. Its status
  # is D4H's, never a problem's. A contents check's Missing answer opens one keyed by
  # `missing_item`, the item that wasn't there, not by its words (`key/1`).
  schema "equipment_problems" do
    belongs_to :team, Team
    belongs_to :equipment_item, EquipmentItem
    belongs_to :check, Check
    belongs_to :missing_item, EquipmentItem
    field :line_text, :string
    field :line_key, :string
    field :note, :string, redact: true
    field :closed_at, :utc_datetime_usec
    field :closed_as, Ecto.Enum, values: [:fixed, :retired]
    belongs_to :closed_by_user, User
    timestamps(type: :utc_datetime_usec)
  end

  @doc """
  What matches an answer to the problem: `{:item, id}` for a missing item, or the line's
  key for a typed line.
  """
  def key(%{missing_item_id: id}) when is_integer(id), do: {:item, id}
  def key(%{line_key: key}), do: key

  @doc "The item's open problems, newest first, with the check that found each."
  def open_for_item(%EquipmentItem{} = item) do
    EquipmentProblem
    |> where([p], p.equipment_item_id == ^item.id and p.team_id == ^item.team_id)
    |> where([p], is_nil(p.closed_at))
    |> order_by([p], desc: p.inserted_at, desc: p.id)
    |> preload(check: :member)
    |> Repo.all()
  end

  @doc "The team's open problems, newest first, with their item and the check that found each."
  def open_for_team(%Team{} = team) do
    EquipmentProblem
    |> where([p], p.team_id == ^team.id and is_nil(p.closed_at))
    |> order_by([p], desc: p.inserted_at, desc: p.id)
    |> preload([:equipment_item, check: :member])
    |> Repo.all()
  end

  @doc "One of the team's problems, open or closed, with its item, or nil."
  def get(%Team{} = team, id) do
    EquipmentProblem
    |> Repo.get_by(id: id, team_id: team.id)
    |> Repo.preload(:equipment_item)
  end

  @doc "Closes the item's open problems `as` `:fixed` or `:retired`, by `user`, at `now`."
  def close_open(%EquipmentItem{} = item, ids, as, user, now) do
    EquipmentProblem
    |> where([p], p.equipment_item_id == ^item.id and p.team_id == ^item.team_id)
    |> where([p], is_nil(p.closed_at))
    |> then(fn query -> if ids == :all, do: query, else: where(query, [p], p.id in ^ids) end)
    |> Repo.update_all(
      set: [closed_at: now, closed_as: as, closed_by_user_id: user && user.id, updated_at: now]
    )
  end
end
