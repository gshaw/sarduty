defmodule App.Model.EquipmentModel do
  use App, :model

  alias App.Field.TrimmedString
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
  alias App.Model.Team
  alias App.Repo
  alias Service.NameSort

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

  @doc "The item's model, or nil when it has none."
  def for_item(%EquipmentItem{d4h_model_id: nil}), do: nil

  def for_item(%EquipmentItem{team_id: team_id, d4h_model_id: d4h_id}),
    do: Repo.get_by(EquipmentModel, team_id: team_id, d4h_model_id: d4h_id)

  @doc "The titles of every item of the model, retired ones too, A to Z."
  def item_titles(%EquipmentModel{team_id: team_id, d4h_model_id: d4h_id}) do
    EquipmentItem
    |> where([i], i.team_id == ^team_id and i.d4h_model_id == ^d4h_id)
    |> select([i], i.title)
    |> Repo.all()
    |> Enum.sort_by(&NameSort.key/1)
  end

  def get_by_d4h_id(%Team{} = team, d4h_id),
    do: Repo.get_by(EquipmentModel, team_id: team.id, d4h_model_id: d4h_id)
end
