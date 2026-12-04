defmodule App.Model.SafetyReportCategory do
  use App, :model

  alias App.Model.Team

  # One of the team's organization's safety report categories (#841), such as BCSARA's
  # Near Miss. A copy per team, kept by App.Operation.RefreshD4HData.UpsertSafetyReports.
  schema "safety_report_categories" do
    belongs_to :team, Team
    field :d4h_category_id, :integer
    field :title, :string
    timestamps(type: :utc_datetime_usec)
  end
end
