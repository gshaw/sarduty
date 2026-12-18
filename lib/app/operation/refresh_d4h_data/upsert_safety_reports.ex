defmodule App.Operation.RefreshD4HData.UpsertSafetyReports do
  @moduledoc """
  Copies the team's safety reports (#841) with its organization's categories and
  severities, and the photos and PDFs on each: every one, in one transaction, keyed by D4H
  id so a report keeps its local id. Reports D4H no longer lists go. A report's files
  stay in D4H; it keeps only their list, and SAR Duty fetches one when someone opens it,
  as for a certificate. Runs while the team has safety reports turned on:
  in the full refresh every night, in the sync when the reports' head moved, and when a
  team admin turns them on.

  A 403 from any of the three lists means the team has D4H's Health and Safety module
  off. It saves nothing, keeps the reports already copied, and turns
  `d4h_safety_reports` off, which hides the pages. It never reaches the sync's
  rejected-key rescue, which would stop every sync for the team.
  """

  import Ecto.Query

  alias App.Adapter.D4H
  alias App.Model.Activity
  alias App.Model.Coordinate
  alias App.Model.SafetyReport
  alias App.Model.SafetyReportCategory
  alias App.Model.SafetyReportSeverity
  alias App.Model.Team
  alias App.Operation.SaveSafetyReport
  alias App.Repo

  require Logger

  @doc "Returns the team, with `d4h_safety_reports` as the read found it."
  def call(d4h, %Team{} = team),
    do: SaveSafetyReport.team_locked(team, fn -> copy(d4h, team) end)

  defp copy(d4h, team) do
    with {:ok, categories} <- D4H.fetch_safety_report_categories(d4h),
         {:ok, severities} <- D4H.fetch_safety_report_severities(d4h),
         {:ok, reports} <- D4H.fetch_safety_reports(d4h) do
      documents = documents(d4h)

      {:ok, :ok} =
        Repo.transaction(fn -> save(team.id, categories, severities, reports, documents) end)

      Logger.info("Copied #{length(reports)} safety reports for team #{team.id}")
      set_enabled(team, true)
    else
      :off -> set_enabled(team, false)
    end
  end

  # A 403 on the documents alone keeps each report's files as they were, never the
  # module off: D4H gave the reports.
  defp documents(d4h) do
    case D4H.fetch_safety_report_documents(d4h) do
      {:ok, documents} -> documents
      :off -> nil
    end
  end

  @doc """
  Replaces the team's copy with what D4H listed. `documents` nil keeps each report's
  files as they were. `:ok`.
  """
  def save(team_id, categories, severities, reports, documents, now \\ DateTime.utc_now()) do
    replace(
      SafetyReportCategory,
      team_id,
      :d4h_category_id,
      Enum.map(categories, &Map.take(&1, [:d4h_category_id, :title])),
      now
    )

    replace(
      SafetyReportSeverity,
      team_id,
      :d4h_severity_id,
      Enum.map(severities, &Map.take(&1, [:d4h_severity_id, :title, :score])),
      now
    )

    activity_ids = activity_ids(team_id, reports)

    documents =
      documents && Enum.group_by(documents, & &1.d4h_target_id, &SafetyReport.document/1)

    replace(
      SafetyReport,
      team_id,
      :d4h_safety_report_id,
      Enum.map(reports, &fields(&1, activity_ids, documents)),
      now
    )

    :ok
  end

  defp fields(%D4H.SafetyReport{} = report, activity_ids, documents) do
    %{
      d4h_safety_report_id: report.d4h_safety_report_id,
      status: if(report.approved, do: :accepted, else: :waiting),
      activity_id: activity_ids[report.d4h_activity_id],
      d4h_category_id: report.d4h_category_id,
      d4h_severity_id: report.d4h_severity_id,
      starts_at: report.starts_at,
      address: report.address,
      coordinate: Coordinate.to_string(report.coordinate, 5),
      description: report.description,
      cause: report.cause,
      measures: report.measures,
      custom_values: report.custom_values
    }
    |> put_documents(documents, report.d4h_safety_report_id)
  end

  defp put_documents(fields, nil, _id), do: fields

  defp put_documents(fields, documents, id),
    do:
      Map.put(
        fields,
        :documents,
        documents |> Map.get(id, []) |> Enum.sort_by(& &1["d4h_document_id"])
      )

  defp activity_ids(team_id, reports) do
    ids = reports |> Enum.map(& &1.d4h_activity_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    Activity
    |> where([a], a.team_id == ^team_id and a.d4h_activity_id in ^ids)
    |> select([a], {a.d4h_activity_id, a.id})
    |> Repo.all()
    |> Map.new()
  end

  # Only what D4H holds, so a report keeps who wrote it, who accepted or declined it, and
  # its send in SAR Duty (#841 step 2).
  defp replaced([row | _rows]),
    do: row |> Map.keys() |> List.delete(:team_id) |> List.delete(:inserted_at)

  defp replaced([]), do: [:updated_at]

  # The delete touches only rows with a D4H id, so a report that hasn't reached D4H stays.
  defp replace(schema, team_id, key, rows, now) do
    rows =
      rows
      |> Enum.uniq_by(& &1[key])
      |> Enum.map(&Map.merge(&1, %{team_id: team_id, inserted_at: now, updated_at: now}))

    # Postgres takes at most 65,535 parameters a statement, and a report has 17.
    for chunk <- Enum.chunk_every(rows, 1000) do
      Repo.insert_all(schema, chunk,
        on_conflict: {:replace, replaced(rows)},
        conflict_target: [:team_id, key]
      )
    end

    ids = Enum.map(rows, & &1[key])

    schema
    |> where([r], r.team_id == ^team_id and not is_nil(field(r, ^key)))
    |> where([r], field(r, ^key) not in ^ids)
    |> Repo.delete_all()
  end

  defp set_enabled(%Team{d4h_safety_reports: enabled} = team, enabled), do: team

  defp set_enabled(team, enabled) do
    Logger.info("D4H safety reports #{if enabled, do: "on", else: "off"} for team #{team.id}")
    team |> Ecto.Changeset.change(d4h_safety_reports: enabled) |> Repo.update!()
  end
end
