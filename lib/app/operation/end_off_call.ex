defmodule App.Operation.EndOffCall do
  @moduledoc """
  Puts a member who is off call back on call now (R35 of #1267): every off call time that
  covers now ends with it. One entered once is over. A weekly one loses only the day that
  covers now, and its later days stay. `who` and the errors are
  App.Operation.AddOffCallTime's, and `{:error, :still_off}` for a member an away period or
  a D4H repeat keeps off call, which this can't end. `{:ok, on_call}` as they are now, also
  when they already were on call.
  """

  alias App.Accounts.User
  alias App.Model.MemberAwayPeriod
  alias App.Model.OffCallTime
  alias App.Model.OnCall
  alias App.Model.Team
  alias App.Operation.ChangeOffCallTime
  alias App.Operation.MatchOffCall
  alias App.Repo

  def call(%Team{} = team, member_id, who, %User{} = user, now \\ DateTime.utc_now()) do
    now = DateTime.truncate(now, :second)

    MatchOffCall.save(team, member_id, user, now, fn team, member ->
      with :ok <- OnCall.check_by(team, member, who, now), do: end_now(team, member, now)
    end)
  end

  defp end_now(team, member, now) do
    on_call = on_call(team, member, now)

    cond do
      on_call.on? -> {:ok, on_call}
      OnCall.can_end?(on_call) -> end_times(team, member, on_call, now)
      true -> {:error, :still_off}
    end
  end

  defp on_call(team, member, now) do
    times = OffCallTime.open_for_member(team, member, now)
    OnCall.of(team, member, times, MemberAwayPeriod.for_member(member), now)
  end

  defp end_times(team, member, on_call, now) do
    Repo.transact(fn ->
      Enum.each(on_call.covering, &end_time(team, &1, now))
      {:ok, on_call(team, member, now)}
    end)
  end

  defp end_time(team, %OffCallTime{days: nil} = time, now) do
    ChangeOffCallTime.keep_removed(team, time)

    # One that starts this second never was.
    if DateTime.before?(time.starts_at, now),
      do:
        time
        |> Ecto.Changeset.change(ends_at: now, changed_at: DateTime.utc_now())
        |> Repo.update!(),
      else: Repo.delete!(time)
  end

  # Its other days are as they were, so the time's own date stays too.
  defp end_time(team, %OffCallTime{} = weekly, now) do
    [day] =
      weekly
      |> OffCallTime.stretches(team.timezone, now)
      |> Enum.filter(&OffCallTime.covers?(&1, now))

    ChangeOffCallTime.keep_removed(team, OffCallTime.day(day))

    weekly
    |> Ecto.Changeset.change(skipped_on: OffCallTime.skip(weekly, day.on).skipped_on)
    |> Repo.update!()
  end
end
