defmodule App.Adapter.D4H.EquipmentKind do
  # A kind, which the app calls a category (#1149). D4H files it under a category of its
  # own, which its item add needs beside the kind. On South Fraser every kind is its
  # organization's.
  defstruct d4h_kind_id: nil,
            title: nil,
            item_type: nil,
            d4h_category_id: nil,
            organization_owned: false

  def build(record) do
    %__MODULE__{
      d4h_kind_id: record["id"],
      title: record["title"],
      item_type: record["type"] && String.downcase(record["type"]),
      d4h_category_id: get_in(record, ["category", "id"]),
      organization_owned: get_in(record, ["owner", "resourceType"]) == "Organisation"
    }
  end
end
