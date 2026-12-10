defmodule App.Adapter.D4H.EquipmentRetiredReason do
  defstruct d4h_retired_reason_id: nil, title: nil

  def build(record),
    do: %__MODULE__{d4h_retired_reason_id: record["id"], title: record["title"]}
end
