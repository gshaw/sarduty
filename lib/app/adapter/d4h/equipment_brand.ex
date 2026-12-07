defmodule App.Adapter.D4H.EquipmentBrand do
  # A team's list includes its organization's brands, owned by the "Organisation" (#1149).
  defstruct d4h_brand_id: nil, title: nil, organization_owned: false

  def build(record) do
    %__MODULE__{
      d4h_brand_id: record["id"],
      title: record["title"],
      organization_owned: get_in(record, ["owner", "resourceType"]) == "Organisation"
    }
  end
end
