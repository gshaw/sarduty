defmodule App.Adapter.D4H.SafetyReportCategory do
  # One of the organization's health and safety categories (#841), such as BCSARA's
  # Near Miss.
  defstruct d4h_category_id: nil, title: nil

  def build(record), do: %__MODULE__{d4h_category_id: record["id"], title: record["title"]}
end
