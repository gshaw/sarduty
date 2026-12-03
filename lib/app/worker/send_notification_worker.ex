defmodule App.Worker.SendNotificationWorker do
  @moduledoc """
  One morning email to one team admin (#847), queued by DispatchNotificationWorker. Its
  args fix the window, so a retry lists the same items whatever the team's time zone is
  by then. Before it sends it checks the reader still gets this kind and the feature is
  still on. It leaves out what anyone with the reader's email sent, and sends nothing
  when that leaves nothing. A refusal is tried 5 times in all over a few hours.
  """

  use Oban.Worker,
    queue: :bulk,
    max_attempts: 5,
    unique: [keys: [:team_id, :kind, :day, :member_id], states: :all, period: :infinity]

  alias App.Mailer.NotificationMailer
  alias App.Model.Certificate
  alias App.Model.Chore
  alias App.Model.Member
  alias App.Model.Team
  alias App.Model.TeamNotification
  alias App.Notification
  alias App.Repo
  alias App.Worker.DispatchNotificationWorker

  @doc "Queues the email to `member` for a dispatch's args. Call it in its transaction."
  def enqueue(%{} = dispatch_args, %Member{id: member_id}) do
    dispatch_args
    |> Map.take(~w(team_id kind day start finish))
    |> Map.put("member_id", member_id)
    |> new()
    |> Oban.insert!()
  end

  # After 30 minutes, an hour, then 90 minutes and 2 hours.
  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: attempt * 30 * 60

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    now = DateTime.utc_now()
    kind = DispatchNotificationWorker.kind(args["kind"])

    with %Team{} = team <- Repo.get(Team, args["team_id"]),
         %Member{} = member <- Repo.get_by(Member, id: args["member_id"], team_id: team.id),
         true <- still_gets?(team, kind, member, now) do
      send(team, kind, member, window(args), now)
    else
      nil -> {:cancel, "the team or its member is gone"}
      false -> :ok
    end
  end

  defp window(args) do
    {:ok, start, _offset} = DateTime.from_iso8601(args["start"])
    {:ok, finish, _offset} = DateTime.from_iso8601(args["finish"])
    {start, finish}
  end

  defp send(team, kind, member, {start, finish}, now) do
    readers = team |> Member.get_current_by_email(member.email, now) |> Enum.map(& &1.id)

    case items(team, kind, start, finish, readers) do
      [] ->
        :ok

      items ->
        team |> NotificationMailer.build(kind, member, items) |> NotificationMailer.deliver()
    end
  end

  defp still_gets?(_team, nil, _member, _now), do: false

  # The same member the dispatch queued, not just their address: another pick who shares
  # it has a send of their own.
  defp still_gets?(team, kind, member, now) do
    Notification.on?(team, kind) and
      team
      |> TeamNotification.get_recipients(kind, now)
      |> Enum.any?(&(&1.id == member.id))
  end

  defp items(team, :chores, start, finish, readers) do
    for chore <- Chore.get_waiting_sent(team, start, finish, readers),
        do: %{name: chore.member.name, date: chore.date}
  end

  defp items(team, :certificates, start, finish, readers) do
    for certificate <- Certificate.get_waiting_sent(team, start, finish, readers) do
      date = certificate.inserted_at |> DateTime.shift_zone!(team.timezone) |> DateTime.to_date()
      %{name: certificate.member.name, date: date}
    end
  end
end
