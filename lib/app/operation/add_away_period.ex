defmodule App.Operation.AddAwayPeriod do
  @moduledoc """
  Adds an away period to a member (#366), found through the team, and records it in the
  member's history. A member marked not a person or retired is never away, so it returns
  `:not_a_person` or `:retired` for one. While the team has On call on, D4H gets its days
  as off call time, never its reason (#1267, App.Operation.MatchOffCall).

  A member back after more than 30 days retired gets that time as an away period, so
  Milestones leave it out (#1189): `rejoined/5`, from Mark as rejoined and from the sync.
  A shorter gap is more likely a retire made by mistake.
  """

  import Ecto.Changeset, only: [apply_action: 2]

  alias App.Accounts.User
  alias App.Model.Member
  alias App.Model.MemberAwayPeriod
  alias App.Model.MemberStandingChange
  alias App.Model.Team
  alias App.Operation.MatchOffCall
  alias App.Repo

  @rejoin_after_days 30

  def call(%Team{} = team, member_id, %User{} = user, params, now \\ DateTime.utc_now()) do
    member = Member.find!(team, member_id)

    with :ok <- check(member, now),
         {:ok, _valid} <- team |> build(member, user, params) |> apply_action(:insert) do
      MatchOffCall.save(team, member.id, user, now, &add_checked(&1, &2, user, params, now))
    end
  end

  @doc """
  Adds the time a member was retired, from `left_at`, their leave date before they
  rejoined, to the day before `now`. `user` is the team admin who marked them rejoined,
  or nil for the sync, whose history then says SAR Duty added it. It is over, so D4H has
  nothing to match, and the sync that adds it waits for no lock. `{:ok, period}`,
  `:none` for a gap of 30 days or less, no leave date, or one added before from that
  day, or `call/5`'s refusals.
  """
  def rejoined(%Team{} = team, %Member{team_id: team_id} = member, left_at, user, now)
      when team_id == team.id do
    params = rejoin_period(left_at, now, team.timezone)

    # A sync that read D4H before Mark as rejoined writes the old leave date back, and
    # the next one clears it again: the same time away, which history keeps after a
    # Delete too (#1189).
    if params && not MemberStandingChange.away_added?(member, params.reason, params.starts_on),
      do: add_checked(team, member, user, params, now),
      else: :none
  end

  def rejoin_period(nil = _left_at, _now, _timezone), do: nil

  def rejoin_period(%DateTime{} = left_at, %DateTime{} = now, timezone) do
    left_on = Service.Convert.local_date(left_at, timezone)
    today = Service.Period.today(now, timezone)

    if Date.diff(today, left_on) > @rejoin_after_days,
      do: %{starts_on: left_on, ends_on: Date.add(today, -1), reason: "Retired"}
  end

  defp check(member, now) do
    cond do
      not Member.current?(member, now) -> :retired
      member.not_a_person -> :not_a_person
      true -> :ok
    end
  end

  defp add_checked(team, member, user, params, now),
    do: with(:ok <- check(member, now), do: add(team, member, user, params))

  defp build(team, member, user, params) do
    MemberAwayPeriod.build_changeset(
      %MemberAwayPeriod{
        team_id: team.id,
        member_id: member.id,
        created_by_user_id: user && user.id
      },
      params
    )
  end

  defp add(team, member, user, params) do
    Repo.transact(fn ->
      with {:ok, period} <- team |> build(member, user, params) |> Repo.insert() do
        MemberStandingChange.insert!(%MemberStandingChange{
          team_id: team.id,
          member_id: member.id,
          user_id: user && user.id,
          action: :away_added,
          details: MemberStandingChange.period_details(period)
        })

        {:ok, period}
      end
    end)
  end
end
