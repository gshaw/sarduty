defmodule App.Model.EquipmentBrand do
  use App, :model

  alias App.Field.TrimmedString
  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentModel
  alias App.Model.Team
  alias App.Repo

  # A copy of one of the team's D4H equipment brands (#1149), kept by the sync with the
  # items, including brands no item has. `organization_owned` marks one the team's
  # organization owns, which the team may see but not change.
  schema "equipment_brands" do
    belongs_to :team, Team
    field :d4h_brand_id, :integer
    field :title, TrimmedString
    field :organization_owned, :boolean, default: false
    timestamps(type: :utc_datetime_usec)
  end

  @doc "One of the team's, by its local id, as a page's route names it."
  def find!(%Team{} = team, id), do: Repo.get_by!(EquipmentBrand, id: id, team_id: team.id)

  def get_by_d4h_id(%Team{} = team, d4h_id),
    do: Repo.get_by(EquipmentBrand, team_id: team.id, d4h_brand_id: d4h_id)

  @doc "The model's brand, or nil when it has none."
  def for_model(%EquipmentModel{d4h_brand_id: nil}), do: nil

  def for_model(%EquipmentModel{team_id: team_id, d4h_brand_id: d4h_id}),
    do: Repo.get_by(EquipmentBrand, team_id: team_id, d4h_brand_id: d4h_id)
end
