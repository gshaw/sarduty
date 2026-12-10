defmodule App.Model.EquipmentRetiredReason do
  use App, :model

  alias App.Field.TrimmedString
  alias App.Model.Team

  schema "equipment_retired_reasons" do
    belongs_to :team, Team
    field :d4h_retired_reason_id, :integer
    field :title, TrimmedString
    timestamps(type: :utc_datetime_usec)
  end
end
