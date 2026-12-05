defmodule App.Worker.SendSafetyReportEmailWorker do
  @moduledoc """
  One safety report's email to one team admin (#841, #847), queued with the report by
  App.Operation.SaveSafetyReport. Before it sends it checks the reader still gets safety
  reports and the report is still there: one deleted as a duplicate or a test sends
  nothing. A refusal is tried 5 times in all over a few hours.
  """

  use Oban.Worker,
    queue: :default,
    max_attempts: 5,
    unique: [keys: [:safety_report_id, :member_id], states: :all, period: :infinity]

  alias App.Mailer.SafetyReportMailer
  alias App.Model.Member
  alias App.Model.SafetyReport
  alias App.Model.Team
  alias App.Model.TeamNotification
  alias App.Notification
  alias App.Repo

  @doc "Queues the email about `report` to `reader`. Call it in the report's transaction."
  def enqueue(%SafetyReport{id: id}, %Member{id: member_id}),
    do: %{safety_report_id: id, member_id: member_id} |> new() |> Oban.insert!()

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: attempt * 30 * 60

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"safety_report_id" => id, "member_id" => member_id}}) do
    now = DateTime.utc_now()

    with %SafetyReport{} = report <- report(id),
         %Member{} = reader <- Repo.get_by(Member, id: member_id, team_id: report.team_id),
         true <- still_gets?(report.team, reader, now) do
      report.team
      |> SafetyReportMailer.build(reader, report, SafetyReport.titles(report.team))
      |> SafetyReportMailer.deliver()
    else
      nil -> {:cancel, "the report or its reader is gone"}
      false -> :ok
    end
  end

  defp report(id) do
    case Repo.get(SafetyReport, id) do
      nil -> nil
      report -> Repo.preload(report, [:team, :member, :activity])
    end
  end

  defp still_gets?(%Team{} = team, reader, now) do
    Notification.on?(team, :safety_reports) and
      team
      |> TeamNotification.get_recipients(:safety_reports, now)
      |> Enum.any?(&(&1.id == reader.id))
  end
end
