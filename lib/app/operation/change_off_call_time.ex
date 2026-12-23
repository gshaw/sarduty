defmodule App.Operation.ChangeOffCallTime do
  @moduledoc """
  Changes a member's off call time (#1267), or deletes it with `delete/5`.
  `who` and the errors are App.Operation.AddOffCallTime's. A day of a repeat made in D4H
  is changed there, so it is `:gone` here, as one deleted since is.

  `fields` are only the ones the person changed. What D4H changed is taken first, under
  the member's lock, and then theirs goes on top, so a form left open never puts back what
  it did not touch. Its hours go together: a new end with the start as it was on the form.
  """

  alias App.Accounts.User
  alias App.Model.OffCallTime
  alias App.Model.OnCall
  alias App.Model.Team
  alias App.Operation.MatchOffCall
  alias App.Repo

  def call(%Team{} = team, id, fields, who, %User{} = user, now \\ DateTime.utc_now()) do
    now = DateTime.truncate(now, :second)

    save(team, id, who, user, now, fn team, time ->
      # Deleted in D4H a moment ago, and changed here since: the later change wins.
      time = Repo.get(OffCallTime, time.id) || fresh(time)
      changed = Ecto.Changeset.change(time, Map.put(fields, :changed_at, now))
      if hours_changed?(changed), do: keep_removed(team, time, now)
      {:ok, Repo.insert_or_update!(changed)}
    end)
  end

  @doc "Deletes the time. `{:ok, time}`, or as `call/6`."
  def delete(%Team{} = team, id, who, %User{} = user, now \\ DateTime.utc_now()) do
    now = DateTime.truncate(now, :second)

    save(team, id, who, user, now, fn team, time ->
      if current = Repo.get(OffCallTime, time.id) do
        keep_removed(team, current, now)
        Repo.delete!(current)
      end

      {:ok, time}
    end)
  end

  defp save(team, id, who, user, now, fun) do
    if time = OffCallTime.find(team, id),
      do:
        MatchOffCall.save(team, time.member_id, user, now, &checked(&1, &2, time, who, now, fun)),
      else: :gone
  end

  defp checked(team, member, time, who, now, fun) do
    with :ok <- OnCall.check_by(team, member, who, now),
         do: Repo.transact(fn -> fun.(team, time) end)
  end

  defp hours_changed?(changeset) do
    now = Ecto.Changeset.apply_changes(changeset)
    OffCallTime.hours(changeset.data) != OffCallTime.hours(now)
  end

  @doc """
  Keeps the hours a time had, for a team D4H has a copy for, until D4H lets go of them:
  App.Operation.MatchOffCall can then tell that the change here is later than one there.
  Never the note. `now` is in whole seconds.
  """
  def keep_removed(%Team{} = team, %OffCallTime{} = time, %DateTime{} = now) do
    if Team.on_call_in_d4h?(team),
      do: Repo.insert!(%{fresh(time) | note: nil, removed_at: now})
  end

  # The same time as a row of its own.
  defp fresh(time) do
    fields =
      time
      |> OffCallTime.hours()
      |> Map.merge(Map.take(time, [:team_id, :member_id, :type, :note, :created_by_user_id]))

    struct!(OffCallTime, fields)
  end
end
