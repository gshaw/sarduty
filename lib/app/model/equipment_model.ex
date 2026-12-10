defmodule App.Model.EquipmentModel do
  use App, :model

  alias App.Field.TrimmedString
  alias App.Model.EquipmentModel
  alias App.Model.Team
  alias App.Repo

  schema "equipment_models" do
    belongs_to :team, Team
    field :d4h_model_id, :integer
    field :d4h_brand_id, :integer
    field :title, TrimmedString
    field :organization_owned, :boolean, default: false
    timestamps(type: :utc_datetime_usec)
  end

  @doc "One of the team's, by its local id, as a page's route names it."
  def find!(%Team{} = team, id), do: Repo.get_by!(EquipmentModel, id: id, team_id: team.id)

  def get_by_d4h_id(%Team{} = team, d4h_id),
    do: Repo.get_by(EquipmentModel, team_id: team.id, d4h_model_id: d4h_id)
end
