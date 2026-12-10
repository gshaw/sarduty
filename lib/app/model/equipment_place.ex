defmodule App.Model.EquipmentPlace do
  use App, :model

  alias App.Field.TrimmedString
  alias App.Model.Team

  schema "equipment_places" do
    belongs_to :team, Team
    field :d4h_location_id, :integer
    field :title, TrimmedString
    timestamps(type: :utc_datetime_usec)
  end
end
