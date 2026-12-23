defmodule App.ViewData.OffCallTimes do
  @moduledoc """
  One member's off call (#1267), for Yours on the On call page, their Standing tab, and
  the Dashboard.
  """
  alias App.Model.D4HOffCallList
  alias App.Model.Member
  alias App.Model.MemberAwayPeriod
  alias App.Model.OffCallTime
  alias App.Model.OnCall
  alias App.Model.Team
  alias App.Operation.MatchOffCall

  @doc "The member's `App.Model.OnCall`, or nil on a team with On call off."
  def on_call(%Team{} = team, %Member{} = member, now) do
    if Team.on_call?(team) do
      times = OffCallTime.open_for_member(team, member, now)
      OnCall.of(team, member, times, MemberAwayPeriod.for_member(member), now)
    end
  end

  @doc "What D4H does not have yet, an `App.Operation.MatchOffCall.Waiting`."
  def waiting(%Team{} = team, %Member{} = member, now) do
    times = OffCallTime.open_for_member(team, member, now)
    periods = MemberAwayPeriod.for_member(member)
    last = D4HOffCallList.for_member(team, member)
    MatchOffCall.waiting(team, member, times, periods, last, now)
  end
end
