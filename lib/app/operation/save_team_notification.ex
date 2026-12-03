defmodule App.Operation.SaveTeamNotification do
  @moduledoc """
  Saves who on a team gets one notification (#847), from its page under Team settings ›
  Notifications: every team admin, the team admins picked, or nobody. Picks are checked
  against the team admins the page lists (Member.get_notified_managers/2), on the server.
  """

  import Ecto.Query

  alias App.Model.Member
  alias App.Model.Team
  alias App.Model.TeamNotification
  alias App.Model.TeamNotificationMember
  alias App.Repo

  @choices ~w(every picked nobody)

  @doc """
  Pure. The `who` and member ids `params` ask for, checked against `allowed`, the ids of
  the team admins who can be picked: `{:ok, who, ids}` or `{:error, message}`. Picks are
  kept only for `:picked`.
  """
  def check(params, allowed) do
    who = params["who"]
    ids = member_ids(params)

    cond do
      who not in @choices -> {:error, "Select who gets it."}
      who != "picked" -> {:ok, String.to_existing_atom(who), []}
      ids == [] -> {:error, "Select at least one team admin, or select Nobody."}
      Enum.all?(ids, &(&1 in allowed)) -> {:ok, :picked, Enum.uniq(ids)}
      true -> {:error, "Select only team admins in the list."}
    end
  end

  @doc "Pure. The member ids in a form's `params`, leaving out any that isn't one."
  def member_ids(params),
    do: params |> Map.get("member_ids", []) |> List.wrap() |> Enum.flat_map(&to_id/1)

  defp to_id(id) when is_integer(id), do: [id]

  defp to_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> [n]
      _other -> []
    end
  end

  defp to_id(_id), do: []

  @doc "Checks and saves `params` for `kind`: `{:ok, team}` or `{:error, message}`."
  def call(%Team{} = team, kind, params, now) do
    allowed = team |> Member.get_notified_managers(now) |> Enum.map(& &1.id)

    with {:ok, who, ids} <- check(params, allowed) do
      save(team, kind, who, ids)
    end
  end

  @doc """
  Saves `who` and the picks `member_ids` for `kind` without checking them, in one
  transaction. For a Try a demo team's builder, whose team admins have no logins yet.
  """
  def save(%Team{} = team, kind, who, member_ids) do
    now = DateTime.utc_now()

    Repo.transaction(fn ->
      Repo.insert!(
        %TeamNotification{team_id: team.id, kind: kind, who: who},
        on_conflict: [set: [who: who, updated_at: now]],
        conflict_target: [:team_id, :kind]
      )

      TeamNotificationMember
      |> where([p], p.team_id == ^team.id and p.kind == ^kind)
      |> Repo.delete_all()

      for id <- member_ids do
        Repo.insert!(%TeamNotificationMember{team_id: team.id, kind: kind, member_id: id})
      end

      team
    end)
  end
end
