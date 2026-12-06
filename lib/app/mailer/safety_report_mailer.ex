defmodule App.Mailer.SafetyReportMailer do
  @moduledoc """
  The email a team admin on Notifications' Safety reports row gets the moment a member
  sends a report (#841, #847): who sent it, its category, severity, and when, with a
  link. Never what happened, the cause, or what was done: reports hold health details.
  Plain text, Reply-To the member who sent it. Sent from App.Worker.SendSafetyReportEmailWorker.
  """
  import Swoosh.Email

  alias App.Mailer
  alias App.Model.Member
  alias App.Model.SafetyReport
  alias App.Model.Team

  @doc """
  Pure. The email to `reader` on `team` about `report`, with its `member` and `activity`
  loaded, and `titles` (SafetyReport.titles/1) for its category and severity.
  """
  def build(%Team{} = team, %Member{} = reader, %SafetyReport{} = report, titles) do
    new()
    |> Mailer.to_member(reader)
    |> from({"SAR Duty", "noreply@sarduty.com"})
    |> reply_to(reply_address(report.member))
    |> subject(subject_line(report, titles))
    |> text_body(text(team, report, titles))
    |> Mailer.for_team(team)
  end

  @doc "Sends the email build/4 makes. `:ok` or `{:error, reason}`."
  def deliver(%Swoosh.Email{} = email) do
    case Mailer.deliver(email) do
      {:ok, _result} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  # #847 rule 6: an at-once email's replies go to the member who sent it.
  defp reply_address(%Member{name: name, email: email}) when is_binary(email) and email != "",
    do: {name, String.trim(email)}

  defp reply_address(_member), do: App.Support.email()

  defp subject_line(report, titles) do
    name = SafetyReport.category(report, titles) || "A report"

    case report.activity do
      nil -> "Safety report: #{name}"
      activity -> "Safety report: #{name} on #{activity.title}"
    end
  end

  defp text(team, report, titles) do
    base = Web.Endpoint.url() <> "/teams/#{team.subdomain}"
    on = if report.activity, do: " on #{report.activity.title}", else: ""

    kind =
      [SafetyReport.category(report, titles), SafetyReport.severity(report, titles)]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" · ")

    facts =
      [kind, report.starts_at && Service.Format.datetime_medium(report.starts_at, team.timezone)]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join("\n")

    """
    #{report.member.name} sent a safety report#{on}.

    #{facts}

    Open the report:
    #{base}/safety-reports/#{report.id}?#{URI.encode_query(link: SafetyReport.link_token(report))}

    What happened is on the report, not in this email. You get it because of #{team.name}'s team settings, under Notifications:
    #{base}/settings/notifications
    """
  end
end
