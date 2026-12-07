defmodule App.Adapter.D4H.SafetyReportSeverity do
  # One of the organization's health and safety severities (#841), with D4H's score.
  defstruct d4h_severity_id: nil, title: nil, score: nil

  def build(record),
    do: %__MODULE__{d4h_severity_id: record["id"], title: record["title"], score: record["score"]}
end
