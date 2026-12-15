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
  # is D4H's, never a problem's.
  schema "equipment_problems" do
    belongs_to :team, Team
    belongs_to :equipment_item, EquipmentItem
    belongs_to :check, Check
    field :line_text, :string
    field :line_key, :string
    field :note, :string, redact: true
    field :closed_at, :utc_datetime_usec
    field :closed_as, Ecto.Enum, values: [:fixed, :retired]
    belongs_to :closed_by_user, User
    timestamps(type: :utc_datetime_usec)
  end

  @doc "The item's open problems, newest first, with the check that found each."
  def open_for_item(%EquipmentItem{} = item) do
    EquipmentProblem
    |> where([p], p.equipment_item_id == ^item.id and p.team_id == ^item.team_id)
    |> where([p], is_nil(p.closed_at))
    |> order_by([p], desc: p.inserted_at, desc: p.id)
    |> preload(check: :member)
    |> Repo.all()
  end
end
