defmodule App.Model.EquipmentPlace do
  use App, :model

  alias App.Field.TrimmedString
  alias App.Model.EquipmentPlace
  alias App.Model.Team
  alias App.Repo

  schema "equipment_places" do
    belongs_to :team, Team
    field :d4h_location_id, :integer
    field :title, TrimmedString
    timestamps(type: :utc_datetime_usec)
  end

  @doc "One of the team's, by its local id, as a page's route names it."
  def find!(%Team{} = team, id), do: Repo.get_by!(EquipmentPlace, id: id, team_id: team.id)

  @doc "The team's places by name, ignoring case, those with nothing in them too."
  def get_all(%Team{} = team) do
    EquipmentPlace
    |> where([p], p.team_id == ^team.id)
    |> Repo.all()
    |> Enum.sort_by(&{String.downcase(&1.title || ""), &1.id})
  end

  def get_by_d4h_id(%Team{} = team, d4h_id),
    do: Repo.get_by(EquipmentPlace, team_id: team.id, d4h_location_id: d4h_id)
end
