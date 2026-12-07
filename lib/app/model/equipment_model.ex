defmodule App.Model.EquipmentModel do
  use App, :model

  alias App.Field.TrimmedString
  alias App.Model.Team

  schema "equipment_models" do
    belongs_to :team, Team
    field :d4h_model_id, :integer
    field :d4h_brand_id, :integer
    field :title, TrimmedString
    field :organization_owned, :boolean, default: false
    timestamps(type: :utc_datetime_usec)
  end
end
