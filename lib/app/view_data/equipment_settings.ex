defmodule App.ViewData.EquipmentSettings do
  @moduledoc """
  Equipment settings' lists (#1149): the team's brands with their models, item places,
  and categories (D4H's kinds), each with its item count, including those no item has.
  A brand's, model's, or category's count is every item with it, retired ones too,
  since the service refuses to delete one any item has. A place counts its items in
  service, as Equipment's Where does, and is unused only with no item of any status in
  it.
  """

  import Ecto.Query

  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentKind
  alias App.Model.EquipmentModel
  alias App.Model.EquipmentPlace
  alias App.Model.Team
  alias App.Repo
  alias App.ViewData.EquipmentList

  @doc """
  What the brand and model plans read: `%{brands:, models:, items:}`, the team's whole
  lists from the copy.
  """
  def lists(%Team{} = team) do
    %{
      brands: all(EquipmentBrand, team),
      models: all(EquipmentModel, team),
      places: all(EquipmentPlace, team),
      kinds: EquipmentKind.get_all(team),
      items: EquipmentItem.get_all(team.id)
    }
  end

  defp all(schema, team), do: schema |> where([r], r.team_id == ^team.id) |> Repo.all()

  @doc """
  Sorted by name ignoring case, numbers by their value, as every table here lists them:
  APX 900 before APX 6000.
  """
  def by_name(records), do: Enum.sort_by(records, &{name_key(&1.title), &1.id})

  defp name_key(title) do
    ~r/\d+/
    |> Regex.split(String.downcase(title || ""), include_captures: true)
    |> Enum.map(&if(&1 =~ ~r/^\d+$/, do: String.to_integer(&1), else: &1))
  end

  @doc """
  The Brands and models table: a row per brand, `%{brand:, count:, models:}`, with
  `models` each `%{model:, count:}`, all by name.
  """
  def brand_rows(%{brands: brands} = lists) do
    brands
    |> by_name()
    |> Enum.map(&brand_row(&1, lists))
  end

  def brand_row(%EquipmentBrand{} = brand, %{models: models, items: items}) do
    model_counts = Enum.frequencies_by(items, & &1.d4h_model_id)

    %{
      brand: brand,
      count: Enum.count(items, &(&1.d4h_brand_id == brand.d4h_brand_id)),
      models:
        models
        |> Enum.filter(&(&1.d4h_brand_id == brand.d4h_brand_id))
        |> by_name()
        |> Enum.map(&%{model: &1, count: Map.get(model_counts, &1.d4h_model_id, 0)})
    }
  end

  def brand_items(%EquipmentBrand{} = brand, items),
    do: Enum.filter(items, &(&1.d4h_brand_id == brand.d4h_brand_id))

  @doc """
  The Item places table: a row per place, `%{place:, count:, used?:}`, by name. `count`
  is its items in service, at any depth, as Equipment's Where counts them; `used?` is
  whether any item of any status is in it.
  """
  def place_rows(%{places: places, items: items}) do
    rows = EquipmentList.rows(items)

    in_service =
      rows
      |> Enum.filter(&(&1.item.status == "operational"))
      |> Enum.frequencies_by(& &1.location_id)

    used = MapSet.new(items, & &1.d4h_location_id)

    places
    |> by_name()
    |> Enum.map(fn place ->
      %{
        place: place,
        count: Map.get(in_service, place.d4h_location_id, 0),
        used?: MapSet.member?(used, place.d4h_location_id)
      }
    end)
  end

  @doc "The items in `place`, at any depth, of any status, by name."
  def place_items(%EquipmentPlace{} = place, items) do
    items
    |> EquipmentList.rows()
    |> Enum.filter(&(&1.location_id == place.d4h_location_id))
    |> Enum.map(& &1.item)
  end

  @doc "The Categories table: a row per category, `%{kind:, count:}`, by name."
  def category_rows(%{kinds: kinds, items: items}) do
    counts = Enum.frequencies_by(items, & &1.d4h_kind_id)

    kinds
    |> by_name()
    |> Enum.map(&%{kind: &1, count: Map.get(counts, &1.d4h_kind_id, 0)})
  end

  def category_items(%EquipmentKind{} = kind, items),
    do: Enum.filter(items, &(&1.d4h_kind_id == kind.d4h_kind_id))

  @doc """
  Why a brand, model, place, or category that `count` items have can't be deleted, then
  `fix`, what to do instead.
  """
  def in_use_text(title, count, fix) do
    items = Service.Format.count(count, one: "%d item", many: "%d items")
    "#{title} has #{items}, so it can't be deleted. #{fix}"
  end
end
