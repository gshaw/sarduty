defmodule App.Mailer.NotificationMailer do
  @moduledoc """
  The morning email (#847): one to a team admin picked for certificates or chores,
  listing what members sent the day before that still waits. It names each item's member
  and its day, never what they did, the file, or a note. Plain text, Reply-To SAR Duty.
  Sent from App.Worker.SendNotificationWorker.
  """
  import Swoosh.Email

  alias App.Mailer
  alias App.Model.Member
  alias App.Model.Team

  @doc """
  Pure. The email to `member` on `team` for `kind`, `:certificates` or `:chores`, listing
  `items`, each `%{name:, date:}`: the member's name and the day, a Date.
  """
  def build(%Team{} = team, kind, %Member{} = member, items) when items != [] do
    new()
    |> Mailer.to_member(member)
    |> from({"SAR Duty", "noreply@sarduty.com"})
    |> reply_to(App.Support.email())
    |> subject("#{team.name}: #{count(kind, length(items))} to accept")
    |> text_body(text(team, kind, items))
    |> Mailer.for_team(team)
  end

  @doc "Sends the email build/4 makes. `:ok` or `{:error, reason}`."
  def deliver(%Swoosh.Email{} = email) do
    case Mailer.deliver(email) do
      {:ok, _result} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp count(:chores, n), do: Service.Format.count(n, one: "1 chore", many: "%d chores")

  defp count(:certificates, n),
    do: Service.Format.count(n, one: "1 certificate", many: "%d certificates")

  defp verb(:chores), do: "logged"
  defp verb(:certificates), do: "sent"

  defp text(team, kind, items) do
    n = length(items)
    {wait, them} = if n == 1, do: {"It waits", "it"}, else: {"They wait", "them"}
    base = Web.Endpoint.url() <> "/teams/#{team.subdomain}"

    lines =
      items
      |> Enum.sort_by(&{String.downcase(&1.name), &1.date}, fn {a, d1}, {b, d2} ->
        if a == b, do: Date.compare(d1, d2) != :gt, else: a <= b
      end)
      |> Enum.map_join("\n", &"- #{&1.name}, #{Service.Format.date_short(&1.date)}")

    """
    Members #{verb(kind)} #{count(kind, n)} since yesterday morning. #{wait} for a team admin.

    #{lines}

    Accept or decline #{them} on the Dashboard:
    #{base}

    You get this email because of #{team.name}'s team settings, under Notifications:
    #{base}/settings/notifications
    """
  end
end
