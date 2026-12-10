defmodule App.Model.EquipmentKind do
  use App, :model

  alias App.Field.TrimmedString
  alias App.Model.EquipmentKind
  alias App.Model.Team
  alias App.Repo

  # A copy of one of the team's D4H equipment kinds (#1149), which the app calls
  # categories, kept by the sync with the items. D4H files each kind under a category of
  # its own, `d4h_category_id`, which its item add needs beside the kind. `item_type` is
  # the type its items take: equipment, vehicle, or supply.
  schema "equipment_kinds" do
    belongs_to :team, Team
    field :d4h_kind_id, :integer
    field :title, TrimmedString
    field :item_type, :string
    field :d4h_category_id, :integer
    field :organization_owned, :boolean, default: false
    timestamps(type: :utc_datetime_usec)
  end

  @doc "The team's categories by name, ignoring case."
  def get_all(%Team{} = team) do
    EquipmentKind
    |> where([k], k.team_id == ^team.id)
    |> Repo.all()
    |> Enum.sort_by(&{String.downcase(&1.title || ""), &1.id})
  end

  @doc "One of the team's, by its local id, as a page's route names it."
  def find!(%Team{} = team, id), do: Repo.get_by!(EquipmentKind, id: id, team_id: team.id)

  def get_by_d4h_id(%Team{} = team, d4h_kind_id),
    do: Repo.get_by(EquipmentKind, team_id: team.id, d4h_kind_id: d4h_kind_id)
end
