defmodule App.Adapter.D4H.EquipmentGroup do
  # What D4H files kinds under (#1224). D4H's API calls it an equipment category and the
  # kinds inside it what SAR Duty calls categories, so this is a group.
  defstruct d4h_group_id: nil, title: nil, organization_owned: false

  def build(record) do
    %__MODULE__{
      d4h_group_id: record["id"],
      title: record["title"],
      organization_owned: get_in(record, ["owner", "resourceType"]) == "Organisation"
    }
  end
end
