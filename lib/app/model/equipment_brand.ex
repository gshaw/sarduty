defmodule App.Model.EquipmentBrand do
  use App, :model

  alias App.Field.TrimmedString
  alias App.Model.Team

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
end
