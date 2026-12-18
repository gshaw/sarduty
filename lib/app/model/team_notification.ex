defmodule App.Model.TeamNotification do
  use App, :model

  alias App.Model.Member
  alias App.Model.Team
  alias App.Model.TeamNotification
  alias App.Model.TeamNotificationMember
  alias App.Repo

  # Who on a team gets one notification (#847): every team admin, the team admins picked
  # (TeamNotificationMember), or nobody. No row is Nobody. Who that is now is read when
  # it is needed, never stored: recipients/4.
  schema "team_notifications" do
    belongs_to :team, Team
    field :kind, Ecto.Enum, values: App.Notification.kinds()
    field :who, Ecto.Enum, values: [:every, :picked, :nobody]
    timestamps(type: :utc_datetime_usec)
  end

  @doc """
  Pure. Who gets `kind` now, from what the team saved, `who` (nil for nothing saved) and
  `pick_ids`, and its `team_admins`, Member.get_notified_managers/2's list. One member
  per email, the first A to Z. Picked keeps the picks still in `team_admins`; with none
  left, a kind that falls back (App.Notification.falls_back?/1) goes to every team admin.
  """
  def recipients(kind, who, pick_ids, team_admins) do
    case who do
      :every ->
        one_per_email(team_admins)

      :picked ->
        picked(kind, Enum.filter(team_admins, &(&1.id in pick_ids)), team_admins)

      _nobody ->
        []
    end
  end

  defp picked(kind, [], team_admins),
    do: if(App.Notification.falls_back?(kind), do: one_per_email(team_admins), else: [])

  defp picked(_kind, picked, _team_admins), do: one_per_email(picked)

  # Trimmed, as D4H may keep a space after an address and a mail service takes it as is.
  defp one_per_email(members) do
    members
    |> Enum.uniq_by(&Service.Email.normalize(&1.email))
    |> Enum.map(&%{&1 | email: String.trim(&1.email)})
  end

  @doc """
  Pure. What the tab's Who gets it cell says: `{:picked, members}`, `{:every, members}`
  (also for picks all gone where the kind falls back), or `:nobody`.
  """
  def shown(kind, who, pick_ids, team_admins) do
    members = recipients(kind, who, pick_ids, team_admins)

    cond do
      who == :picked and Enum.any?(members, &(&1.id in pick_ids)) ->
        {:picked, members}

      who == :every or (who == :picked and App.Notification.falls_back?(kind)) ->
        {:every, members}

      true ->
        :nobody
    end
  end

  @doc """
  What `team` saved for `kind`: `%{who:, pick_ids:}`, `who` the kind's start
  (App.Notification.starts/1) when nothing is.
  """
  def get_setting(%Team{} = team, kind) do
    # One query, so a save between two can't pair the old choice with the new picks.
    case team |> setting_query(kind) |> Repo.all() do
      [] -> %{who: App.Notification.starts(kind), pick_ids: []}
      [{who, _id} | _] = rows -> %{who: who, pick_ids: picks(rows)}
    end
  end

  defp setting_query(team, kind) do
    TeamNotification
    |> where([n], n.team_id == ^team.id and n.kind == ^kind)
    |> join(:left, [n], p in TeamNotificationMember,
      on: p.team_id == n.team_id and p.kind == n.kind
    )
    |> order_by([_n, p], p.member_id)
    |> select([n, p], {n.who, p.member_id})
  end

  # One row with no member when nobody is picked.
  defp picks(rows), do: for({_who, id} <- rows, id, do: id)

  @doc "Who gets `kind` on `team` at `now`: recipients/4 with what the database holds."
  def get_recipients(%Team{} = team, kind, now) do
    %{who: who, pick_ids: pick_ids} = get_setting(team, kind)
    recipients(kind, who, pick_ids, Member.get_notified_managers(team, now))
  end
end
