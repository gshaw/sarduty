defmodule App.Adapter.D4H.EquipmentPlace do
  defstruct d4h_location_id: nil, title: nil

  def build(record), do: %__MODULE__{d4h_location_id: record["id"], title: record["title"]}
end
