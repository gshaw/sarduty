defmodule App.Model.Checklist do
  use App, :model

  alias App.Field.TrimmedString
  alias App.Model.Checklist
  alias App.Model.ChecklistItem
  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentKind
  alias App.Model.EquipmentModel
  alias App.Model.Group
  alias App.Model.Team
  alias App.Repo

  # A checklist (#407): lines a member answers on a phone, for the items it covers. It
  # covers a D4H category or model, matched by the copy's ids so an item added later gets
  # it, or items picked by name. Only items In service or Unserviceable are covered.
  # `lines` are `%{"text" => _, "heading" => bool}`, in order; `readings` are the numbers
  # a check writes down. `everyone` or `group` says who it's for; a checklist whose group
  # was deleted has neither (docs/checklists.md). `how_often_set_at` is when its How often
  # last changed, which a due day starts from.
  @how_often [
    {"Before each use", :before_use},
    {"After each activity it goes on", :after_activity},
    {"Every week", :every_week},
    {"Every 2 weeks", :every_2_weeks},
    {"Every 4 weeks", :every_4_weeks},
    {"Any time", :any_time}
  ]

  schema "checklists" do
    belongs_to :team, Team
    field :name, TrimmedString
    field :lines, {:array, :map}, default: []
    field :readings, {:array, :string}, default: []
    field :covers, Ecto.Enum, values: [:kind, :model, :items]
    field :d4h_kind_id, :integer
    field :d4h_model_id, :integer
    field :how_often, Ecto.Enum, values: Enum.map(@how_often, &elem(&1, 1))
    field :how_often_set_at, :utc_datetime_usec
    field :everyone, :boolean, default: false
    belongs_to :group, Group
    has_many :checklist_items, ChecklistItem
    timestamps(type: :utc_datetime_usec)
  end

  @doc "How often a check is due, as `{label, value}`, in the form's order."
  def how_often_options, do: @how_often

  @doc ~s(How often, as people read it: "Every week".)
  def how_often_label(value), do: Enum.find_value(@how_often, fn {l, v} -> v == value && l end)

  @doc "The statuses an item a checklist covers has: In service and Unserviceable."
  def covered_statuses, do: ["operational", "unserviceable"]

  def find!(%Team{} = team, id),
    do: Checklist |> Repo.get_by!(id: id, team_id: team.id) |> Repo.preload(:group)

  def get(%Team{} = team, id),
    do: Checklist |> Repo.get_by(id: id, team_id: team.id) |> Repo.preload(:group)

  @doc "The team's checklists, A to Z, ignoring case."
  def get_all(%Team{} = team) do
    Checklist
    |> where([c], c.team_id == ^team.id)
    |> preload(:group)
    |> Repo.all()
    |> sort()
  end

  defp sort(checklists), do: Enum.sort_by(checklists, &{String.downcase(&1.name), &1.id})

  @doc "The checklists that cover `item` now, A to Z. None for an item no longer in use."
  def covering(%EquipmentItem{} = item) do
    if item.status in covered_statuses() do
      picked = from ci in ChecklistItem, where: ci.equipment_item_id == ^item.id

      Checklist
      |> where([c], c.team_id == ^item.team_id)
      |> where(^covers_item(item, select(picked, [ci], ci.checklist_id)))
      |> preload(:group)
      |> Repo.all()
      |> sort()
    else
      []
    end
  end

  defp covers_item(item, picked) do
    by_items = dynamic([c], c.covers == :items and c.id in subquery(picked))

    by_kind =
      if item.d4h_kind_id,
        do: dynamic([c], c.covers == :kind and c.d4h_kind_id == ^item.d4h_kind_id),
        else: false

    by_model =
      if item.d4h_model_id,
        do: dynamic([c], c.covers == :model and c.d4h_model_id == ^item.d4h_model_id),
        else: false

    dynamic(^by_items or ^by_kind or ^by_model)
  end

  def covers?(%Checklist{} = checklist, %EquipmentItem{} = item),
    do: item |> covering() |> Enum.any?(&(&1.id == checklist.id))

  @doc "The items `checklist` covers now, A to Z."
  def covered_items(%Checklist{} = checklist),
    do: checklist |> covered_items_query() |> Repo.all()

  @doc "The items each of `checklists` covers now, by checklist id, A to Z."
  def covered_items_by_id(checklists),
    do: Map.new(checklists, &{&1.id, covered_items(&1)})

  defp covered_items_query(%Checklist{} = checklist) do
    EquipmentItem
    |> where([i], i.team_id == ^checklist.team_id and i.status in ^covered_statuses())
    |> covered_by(checklist)
    |> order_by([i], asc: i.title, asc: i.id)
  end

  defp covered_by(query, %Checklist{covers: :kind, d4h_kind_id: nil}), do: where(query, false)

  defp covered_by(query, %Checklist{covers: :kind, d4h_kind_id: id}),
    do: where(query, [i], i.d4h_kind_id == ^id)

  defp covered_by(query, %Checklist{covers: :model, d4h_model_id: nil}),
    do: where(query, false)

  defp covered_by(query, %Checklist{covers: :model, d4h_model_id: id}),
    do: where(query, [i], i.d4h_model_id == ^id)

  defp covered_by(query, %Checklist{covers: :items, id: id}) do
    picked = from ci in ChecklistItem, where: ci.checklist_id == ^id, select: ci.equipment_item_id
    where(query, [i], i.id in subquery(picked))
  end

  @doc """
  What a checklist covers beyond the items now: its category's name, or its model brand
  first, "Philips HeartStart". Nil for items picked by name, or one D4H deleted.
  """
  def covered_group(%Checklist{covers: :kind, team_id: team_id, d4h_kind_id: id}) do
    case Repo.get_by(EquipmentKind, team_id: team_id, d4h_kind_id: id) do
      nil -> nil
      kind -> kind.title
    end
  end

  def covered_group(%Checklist{covers: :model, team_id: team_id, d4h_model_id: id}) do
    with %EquipmentModel{} = model <-
           Repo.get_by(EquipmentModel, team_id: team_id, d4h_model_id: id) do
      brand = Repo.get_by(EquipmentBrand, team_id: team_id, d4h_brand_id: model.d4h_brand_id)
      EquipmentItem.model_label(%{brand: brand && brand.title, model: model.title})
    end
  end

  def covered_group(%Checklist{}), do: nil

  @doc "The ids of the items picked by name, for the form."
  def picked_item_ids(%Checklist{id: nil}), do: []

  def picked_item_ids(%Checklist{id: id}) do
    ChecklistItem
    |> where([ci], ci.checklist_id == ^id)
    |> select([ci], ci.equipment_item_id)
    |> Repo.all()
  end

  @doc ~s(Who it's for: "Everyone", the group's name, or nil when its group was deleted.)
  def who(%Checklist{everyone: true}), do: "Everyone"
  def who(%Checklist{group: %Group{title: title}}), do: title
  def who(%Checklist{}), do: nil

  @doc """
  The lines as the page shows them: `{heading, lines}` in order, `heading` nil for lines
  before the first.
  """
  def sections(%Checklist{lines: lines}), do: sections(lines)

  def sections(lines) when is_list(lines) do
    lines
    |> Enum.chunk_while(
      {nil, []},
      fn
        %{"heading" => true, "text" => text}, {heading, acc} ->
          {:cont, {heading, Enum.reverse(acc)}, {text, []}}

        %{"text" => text}, {heading, acc} ->
          {:cont, {heading, [text | acc]}}
      end,
      fn {heading, acc} -> {:cont, {heading, Enum.reverse(acc)}, nil} end
    )
    |> Enum.reject(&match?({nil, []}, &1))
  end

  @doc "The lines a check answers, without headings."
  def check_lines(%Checklist{lines: lines}),
    do: for(%{"text" => text} = line <- lines, !line["heading"], do: text)

  @doc "A line's key, for matching it to an open problem: its words, ignoring case and ends."
  def line_key(text), do: text |> String.trim() |> String.downcase()
end
