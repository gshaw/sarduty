defmodule App.Model.Check do
  use App, :model

  alias App.Model.Check
  alias App.Model.CheckAnswer
  alias App.Model.Checklist
  alias App.Model.EquipmentItem
  alias App.Model.Member
  alias App.Model.Team
  alias App.Repo

  # One run of a checklist on one item (#407), by a member: the checklist's name and lines
  # as they read then, an answer for each line, and the readings written down, as
  # `%{"name" => _, "value" => _}`. A later change to the checklist reaches only checks to
  # come. It goes with its item. `inserted_at` is when it was saved.
  schema "checks" do
    belongs_to :team, Team
    belongs_to :equipment_item, EquipmentItem
    belongs_to :checklist, Checklist
    belongs_to :member, Member
    field :checklist_name, :string
    field :readings, {:array, :map}, default: []
    field :change_set_row_id, :integer
    has_many :answers, CheckAnswer, preload_order: [asc: :position]
    timestamps(type: :utc_datetime_usec)
  end

  @doc "One of the item's checks, with its answers and member, or a 404."
  def find!(%EquipmentItem{} = item, id) do
    Check
    |> Repo.get_by!(id: id, equipment_item_id: item.id, team_id: item.team_id)
    |> Repo.preload([:member, answers: :equipment_problem])
  end

  @doc "The item's checks, newest first, with their answers and member."
  def for_item(%EquipmentItem{} = item) do
    Check
    |> where([c], c.equipment_item_id == ^item.id and c.team_id == ^item.team_id)
    |> order_by([c], desc: c.inserted_at, desc: c.id)
    |> preload([:member, :answers])
    |> Repo.all()
  end

  def any_for_item?(%EquipmentItem{} = item) do
    Check
    |> where([c], c.equipment_item_id == ^item.id and c.team_id == ^item.team_id)
    |> Repo.exists?()
  end

  @doc "The member's checks on the team, newest first, with their item."
  def for_member(%Team{} = team, %Member{} = member) do
    Check
    |> where([c], c.team_id == ^team.id and c.member_id == ^member.id)
    |> order_by([c], desc: c.inserted_at, desc: c.id)
    |> preload([:equipment_item, :answers])
    |> Repo.all()
  end

  @doc """
  The newest value of each reading on the item, by its name ignoring case, as
  `%{value:, at:}`.
  """
  def last_readings(%EquipmentItem{} = item) do
    item
    |> for_item()
    |> Enum.reverse()
    |> Enum.reduce(%{}, fn check, acc ->
      Enum.reduce(check.readings, acc, fn %{"name" => name, "value" => value}, acc ->
        Map.put(acc, Checklist.line_key(name), %{value: value, at: check.inserted_at})
      end)
    end)
  end

  @doc "The item's check whose status write is change set row `row_id`, with its member, or nil."
  def by_status_row(%EquipmentItem{} = item, row_id) do
    Check
    |> where([c], c.equipment_item_id == ^item.id and c.team_id == ^item.team_id)
    |> where([c], c.change_set_row_id == ^row_id)
    |> preload(:member)
    |> Repo.one()
  end

  def problem_count(%Check{answers: answers}),
    do: Enum.count(answers, &(&1.answer in [:problem, :missing]))
end
