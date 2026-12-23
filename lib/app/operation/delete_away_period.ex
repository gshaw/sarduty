defmodule App.Operation.DeleteAwayPeriod do
  @moduledoc """
  Deletes a member's away period (#366), found through the team. The member's history
  keeps its reason and dates. `:gone` when the team has no such period, such as one
  another team admin deleted first. While the team has On call on, D4H puts them back on
  call for its days (#1267, App.Operation.MatchOffCall).
  """

  alias App.Accounts.User
  alias App.Model.MemberAwayPeriod
  alias App.Model.MemberStandingChange
  alias App.Model.Team
  alias App.Operation.MatchOffCall
  alias App.Repo

  def call(%Team{} = team, period_id, %User{} = user, now \\ DateTime.utc_now()) do
    with %MemberAwayPeriod{member_id: member_id} <- find(team, period_id) do
      save = fn team, _member -> team |> find(period_id) |> delete(team, user) end
      MatchOffCall.save(team, member_id, user, now, save)
    end
  end

  defp find(team, period_id), do: MemberAwayPeriod.find(team, period_id) || :gone

  # Another team admin may have deleted it while this waited.
  defp delete(:gone, _team, _user), do: :gone

  defp delete(period, team, user) do
    Repo.transact(fn ->
      Repo.delete!(period)

      MemberStandingChange.insert!(%MemberStandingChange{
        team_id: team.id,
        member_id: period.member_id,
        user_id: user.id,
        action: :away_deleted,
        details: MemberStandingChange.period_details(period)
      })

      {:ok, period}
    end)
  end
end
