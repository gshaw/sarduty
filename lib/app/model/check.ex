defmodule App.Model.Check do
  use App, :model

  alias App.Model.Check
  alias App.Model.CheckAnswer
  alias App.Model.Checklist
  alias App.Model.EquipmentItem
  alias App.Model.Member
  alias App.Model.Team
  alias App.Repo

  @problem_answers CheckAnswer.problem_answers()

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

  def count_for_item(%EquipmentItem{} = item) do
    Check
    |> where([c], c.equipment_item_id == ^item.id and c.team_id == ^item.team_id)
    |> Repo.aggregate(:count)
  end

  def problem_count(%Check{answers: answers}),
    do: Enum.count(answers, &(&1.answer in @problem_answers))

  @doc """
  problem_count/1 in SQL, for reports (#1241): the `problems` and `skipped` answers of each
  of the team's checks, by `check_id`.
  """
  def answer_counts_query(%Team{} = team) do
    CheckAnswer
    |> where([a], a.team_id == ^team.id)
    |> group_by([a], a.check_id)
    |> select([a], %{
      check_id: a.check_id,
      problems: filter(count(a.id), a.answer in @problem_answers),
      skipped: filter(count(a.id), a.answer == :skip)
    })
  end

  @doc """
  A check's readings as one text, "Odometer (km) 84,212; Engine hours 1204.5", in their
  order, or nil for none: each value as `Web.CheckText.reading/1` writes it.
  """
  def readings_dynamic do
    dynamic(
      [c],
      fragment(
        """
        (SELECT string_agg((r.value->>'name') || ' ' ||
          CASE WHEN r.value->>'value' ~ '^-{0,1}[0-9]+$'
          THEN to_char((r.value->>'value')::numeric, 'FM999,999,999,999,999,990')
          ELSE r.value->>'value' END, '; ' ORDER BY r.n)
        FROM jsonb_array_elements(?) WITH ORDINALITY AS r(value, n))
        """,
        c.readings
      )
    )
  end
end
