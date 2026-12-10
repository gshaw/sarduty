defmodule App.Adapter.D4H.EquipmentModel do
  defstruct d4h_model_id: nil, d4h_brand_id: nil, title: nil, organization_owned: false

  def build(record) do
    %__MODULE__{
      d4h_model_id: record["id"],
      d4h_brand_id: get_in(record, ["brand", "id"]),
      title: record["title"],
      organization_owned: get_in(record, ["owner", "resourceType"]) == "Organisation"
    }
  end
end
