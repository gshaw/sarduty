defmodule App.Model.SafetyReportSeverity do
  use App, :model

  alias App.Model.Team

  # One of the team's organization's safety report severities (#841). A copy per team,
  # kept by App.Operation.RefreshD4HData.UpsertSafetyReports.
  schema "safety_report_severities" do
    belongs_to :team, Team
    field :d4h_severity_id, :integer
    field :title, :string
    field :score, :integer
    timestamps(type: :utc_datetime_usec)
  end
end
