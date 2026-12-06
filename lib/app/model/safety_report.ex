defmodule App.Model.SafetyReport do
  use App, :model

  alias App.Model.Activity
  alias App.Model.SafetyReport
  alias App.Model.SafetyReportCategory
  alias App.Model.SafetyReportSeverity
  alias App.Model.Team
  alias App.Repo

  # A copy of one of the team's D4H safety reports (#841), kept by
  # App.Operation.RefreshD4HData.UpsertSafetyReports. Accepted is approved in D4H; Waiting
  # isn't yet. Reports hold injuries and illness, so only team admins see them.
  # `custom_values` is keyed by the D4H field id, as an activity's are.
  schema "safety_reports" do
    belongs_to :team, Team
    field :d4h_safety_report_id, :integer
    field :status, Ecto.Enum, values: [:waiting, :accepted], default: :waiting
    belongs_to :activity, Activity
    field :d4h_category_id, :integer
    field :d4h_severity_id, :integer
    field :starts_at, :utc_datetime
    field :address, :string, redact: true
    field :coordinate, :string, redact: true
    field :description, :string, redact: true
    field :cause, :string, redact: true
    field :measures, :string, redact: true
    field :custom_values, :map, default: %{}, redact: true
    timestamps(type: :utc_datetime_usec)
  end

  @doc "The team's accepted reports, newest first, one with no date last."
  def accepted(%Team{} = team) do
    SafetyReport
    |> where([r], r.team_id == ^team.id and r.status == :accepted)
    |> order_by([r], desc_nulls_last: r.starts_at, desc: r.id)
    |> preload(:activity)
    |> Repo.all()
  end

  @doc "One of the team's accepted reports by its local id, with its activity. Raises."
  def get_accepted!(%Team{} = team, id) do
    SafetyReport
    |> where([r], r.team_id == ^team.id and r.status == :accepted)
    |> preload(:activity)
    |> Repo.get!(id)
  end

  @doc """
  The team's category and severity titles, as `%{categories: %{d4h_id => title},
  severities: %{d4h_id => title}}`.
  """
  def titles(%Team{} = team) do
    %{
      categories: titles(SafetyReportCategory, :d4h_category_id, team),
      severities: titles(SafetyReportSeverity, :d4h_severity_id, team)
    }
  end

  defp titles(schema, key, team) do
    schema
    |> where([r], r.team_id == ^team.id)
    |> select([r], {field(r, ^key), r.title})
    |> Repo.all()
    |> Map.new()
  end

  @doc "Its category's title, or nil when D4H no longer lists it."
  def category(%SafetyReport{d4h_category_id: id}, titles), do: titles.categories[id]

  @doc "Its severity's title, or nil when D4H no longer lists it."
  def severity(%SafetyReport{d4h_severity_id: id}, titles), do: titles.severities[id]

  @doc """
  What a report is called: its category and the day it happened, as "Near Miss, Oct 30,
  2026"; the category alone with no date; and "Safety report" for a category D4H no
  longer lists.
  """
  def title(%SafetyReport{} = report, titles, timezone) do
    name = category(report, titles) || "Safety report"

    case report.starts_at do
      nil -> name
      at -> "#{name}, #{Service.Format.date_short(at, timezone)}"
    end
  end
end
