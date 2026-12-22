defmodule App.ViewData.OnCallPeople do
  @moduledoc """
  Who the On call page lists (#1267): every member the team counts, by name, each as
  `%{member:, standing:, on_call:}`. `standing` is as the reader sees it, and `on_call` is
  an `App.Model.OnCall`.
  """
  import Ecto.Query

  alias App.Model.Member
  alias App.Model.MemberAwayPeriod
  alias App.Model.OffCallTime
  alias App.Model.OnCall
  alias App.Model.Standing
  alias App.Model.Team
  alias App.Repo

  def load(%Team{} = team, now, team_admin?) do
    members = members(team, now)
    standings = Standing.visible_by_member(team, members, now, team_admin?)
    times = OffCallTime.open_by_member(team, now)
    periods = team.id |> MemberAwayPeriod.get_all_for_team() |> Enum.group_by(& &1.member_id)

    for %{id: id} = member <- members do
      on_call = OnCall.of(team, member, Map.get(times, id, []), Map.get(periods, id, []), now)
      %{member: member, standing: standings[id], on_call: on_call}
    end
  end

  defp members(team, now) do
    Member
    |> where([m], m.team_id == ^team.id)
    |> Member.current_query(now)
    |> Member.counted_query()
    |> order_by([m], asc: m.name, asc: m.id)
    |> Repo.all()
  end
end
