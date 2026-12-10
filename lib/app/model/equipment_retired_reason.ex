defmodule App.Model.EquipmentRetiredReason do
  use App, :model

  alias App.Field.TrimmedString
  alias App.Model.EquipmentRetiredReason
  alias App.Model.Team
  alias App.Repo

  schema "equipment_retired_reasons" do
    belongs_to :team, Team
    field :d4h_retired_reason_id, :integer
    field :title, TrimmedString
    timestamps(type: :utc_datetime_usec)
  end

  @doc "The team's reasons in D4H's order, which keeps Other after the rest on South Fraser."
  def get_all(%Team{} = team) do
    EquipmentRetiredReason
    |> where([r], r.team_id == ^team.id)
    |> order_by([r], asc: r.d4h_retired_reason_id)
    |> Repo.all()
  end

  def get_by_d4h_id(%Team{}, nil), do: nil

  def get_by_d4h_id(%Team{} = team, d4h_retired_reason_id),
    do:
      Repo.get_by(EquipmentRetiredReason,
        team_id: team.id,
        d4h_retired_reason_id: d4h_retired_reason_id
      )
end
