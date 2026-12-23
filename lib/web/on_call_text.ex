defmodule Web.OnCallText do
  @moduledoc """
  On call's words (#1267), the same on the On call page, a member's Standing tab, and the
  Dashboard. Times are on the team's clock.
  """
  alias App.Model.MemberAwayPeriod
  alias App.Model.OffCallTime
  alias App.Model.OnCall
  alias App.Model.Team
  alias Service.Format

  @doc "When an `App.Model.OnCall`'s `until` is, or nil: a time, or the last day away."
  def until(nil, _now, _team), do: nil
  def until(%Date{} = last_day, _now, _team), do: Format.date_medium(last_day)
  def until(at, now, %Team{} = team), do: Format.datetime_coming_up(at, now, team.timezone)

  @doc ~s("Off call until Sun Dec 27, 18:00", or "On call" with nothing coming.)
  def state(%OnCall{on?: on?, until: until}, now, team) do
    call = if on?, do: "On call", else: "Off call"
    if until, do: "#{call} until #{until(until, now, team)}", else: call
  end

  @doc "When a time, an away period, or hours only D4H has are, as a table's row reads."
  def when_text(%OffCallTime{days: [_ | _]} = time, _now, _team),
    do: Format.weekly(time.days, time.start_time, time.finish_time, time.last_on)

  def when_text(%MemberAwayPeriod{} = period, _now, _team),
    do: Format.date_medium_span(period.starts_on, period.ends_on)

  def when_text(%{starts_at: starts_at, ends_at: ends_at}, now, team),
    do: Format.datetime_range_coming_up(starts_at, ends_at, now, team.timezone)

  @doc "Under a time, or an away period, that D4H does not have (R52 of #1267), or nil."
  def waiting_text(%OffCallTime{id: id}, waiting, service),
    do: if(MapSet.member?(waiting.times, id), do: missing(service))

  def waiting_text(%MemberAwayPeriod{id: id}, waiting, service),
    do: if(MapSet.member?(waiting.periods, id), do: missing(service))

  # Hours nothing here has any more.
  def waiting_text(%{starts_at: _}, _waiting, service), do: "#{service} still has this time."

  def missing(service), do: "#{service} does not have it yet."

  @doc "In place of Change, for a day of a repeat made on D4H's website."
  def change_there(service), do: "Change it in #{service}."

  @doc "What End off call asks first, from who it is for: `:you`, or the member's name."
  def end_question(%OnCall{covering: covering}, who) do
    weekly? = Enum.any?(covering, &OffCallTime.weekly?/1)
    stays = if weekly?, do: " Every other day of the weekly time stays.", else: ""
    "End off call? #{subject(who)} on call from now.#{stays}"
  end

  @doc "What Delete off call asks first."
  def delete_question(%OffCallTime{} = time, who, now, team) do
    "Delete #{when_text(time, now, team)}? #{subject(who)} on call then, unless another time covers it."
  end

  defp subject(:you), do: "You are"
  defp subject(name), do: "#{name} is"
end
