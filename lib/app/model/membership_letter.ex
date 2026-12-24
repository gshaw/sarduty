defmodule App.Model.MembershipLetter do
  @moduledoc """
  A membership letter (#1260) is a published PDF of the definition `Membership letter`,
  priv/documents/membership_letter.txt, for a member's day: its subject is
  `member:45:2026-12-20`, so a new day's letter never replaces the last. This module is
  who may get one, and whether the member of one is still a member.
  App.Operation.GetMembershipLetter publishes it.
  """

  import Ecto.Query

  alias App.Model.Member
  alias App.Model.PublishedPDF
  alias App.Model.Standing
  alias App.Model.Team
  alias App.Repo

  @name "Membership letter"

  def name, do: @name

  @doc "A member's day, which a letter is for: `member:45:2026-12-20`."
  def subject(member_id, %Date{} = day), do: "member:#{member_id}:#{Date.to_iso8601(day)}"

  @doc """
  Pure. Why `who`, the `:member` or a `:team_admin`, may not get a letter for a member
  with this standing, or nil when they may: `:letters_off` or `:id_cards_off` for the
  team's settings, `:not_current` for someone retired, retiring, or not a person. The
  verify site vouches for the team, so a letter needs ID cards on, which SAR Duty checks
  first. The Membership letters switch is the team agreeing to letters nobody checks, so
  a team admin doesn't need it.
  """
  def refusal(%Team{} = team, standing, who) when who in [:member, :team_admin] do
    cond do
      who == :member and not members_get_them?(team) -> :letters_off
      not team.id_cards_enabled -> :id_cards_off
      Standing.kind(standing) not in [:active, :away] -> :not_current
      true -> nil
    end
  end

  @doc "Whether the team's members get letters themselves: the switch, and what it needs."
  def members_get_them?(%Team{} = team),
    do: team.member_logins and team.id_cards_enabled and team.membership_letters_enabled

  def allowed?(team, standing, who), do: refusal(team, standing, who) == nil

  def find_for_member!(%Member{} = member, id) do
    PublishedPDF
    |> where([p], p.id == ^id and p.name == @name)
    |> where([p], p.team_id == ^member.team_id and p.member_id == ^member.id)
    |> where([p], is_nil(p.withdrawn_at))
    |> Repo.one!()
  end

  @doc """
  For a letter's verify page, its member and whether they are still one on `now`, by the
  ID card's rule: `{:member, member}` or `{:former, member}`. Nil for any other PDF. A
  form may have the same name, but no member.
  """
  def member_today(%PublishedPDF{name: @name, member_id: id}, now) when is_integer(id) do
    member = Member |> Repo.get!(id) |> Repo.preload(:team)
    if Member.good_standing?(member, now), do: {:member, member}, else: {:former, member}
  end

  def member_today(%PublishedPDF{}, _now), do: nil
end
