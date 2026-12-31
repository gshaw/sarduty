defmodule App.Operation.SetTeamIdCards do
  @moduledoc """
  Lets a team issue ID cards, or stops it. A card verifies on SAR Duty's verify site, and
  anyone can sign up a team on SAR Duty Records, so a SAR Duty admin checks a team before
  it may issue them: when turning on its cards, or when adding it to an organization
  (#512). So a SAR Duty admin acts, from the team's admin page, /admin/teams/:id (#513),
  or one of the team's own organization admins, from its page in the organization. Anyone
  else is refused, which also stops someone removed, or a team taken out of the
  organization, while the page is still open.

  Turning it off cancels every live card on the team, with a job per card that tells
  phones holding one to fetch the voided pass, so turning it back on never wakes old
  cards. It also turns off the team's Every member gets a card
  (App.Operation.IssueEveryMemberCard). Turning it on checks who has a photo first,
  unless Member photos already keeps that current (#110). Either way the team's team admins get an email:
  `emails` are the ones the page's confirm counted, from TeamAdminMailer.recipients/2,
  and the mailer sends only to those still on that list (#1128).
  """

  import Ecto.Query

  alias App.Accounts.User
  alias App.Mailer.TeamAdminMailer
  alias App.Model.Event
  alias App.Model.MemberCard
  alias App.Model.OrganizationAdmin
  alias App.Model.Team
  alias App.Operation.CheckMemberPhoto
  alias App.Repo
  alias App.Worker.UpdateCardWorker

  def call(%Team{} = team, enabled, %User{} = user, emails, now \\ DateTime.utc_now())
      when is_boolean(enabled) and is_list(emails) do
    if allowed?(team, user),
      do: set(team, enabled, user, emails, now),
      else: {:error, :forbidden}
  end

  @doc "Whether the user may turn the team's ID cards on or off."
  def allowed?(_team, %User{is_admin: true}), do: true

  # The team's organization now, not as the page loaded it: a team removed from the
  # organization while its page is open is no longer theirs.
  def allowed?(%Team{id: id}, %User{} = user) do
    organization_id =
      Team |> where([t], t.id == ^id) |> select([t], t.organization_id) |> Repo.one()

    OrganizationAdmin.admin_of?(organization_id, user)
  end

  defp set(team, enabled, user, emails, now) do
    CheckMemberPhoto.check_turning_on(team, %{team | id_cards_enabled: enabled}, now)

    {:ok, {team, revoked}} =
      Repo.transaction(fn ->
        MemberCard.hold!(team)
        team = team |> Ecto.Changeset.change(changes(enabled)) |> Repo.update!()
        revoked = if enabled, do: [], else: MemberCard.revoke_team!(team, now)
        UpdateCardWorker.enqueue_all(revoked)
        kind = if enabled, do: :id_cards_turned_on, else: :id_cards_turned_off

        Event.record!(kind,
          team_id: team.id,
          user_id: user.id,
          data: %{revoked: length(revoked)}
        )

        {team, revoked}
      end)

    TeamAdminMailer.deliver_id_cards(team, enabled, user.email, length(revoked), emails, now)
    {:ok, team}
  end

  # Every member gets a card (#893) waits on ID cards, so off turns it off too, and
  # turning ID cards back on leaves it for a team admin to turn on again.
  defp changes(true), do: [id_cards_enabled: true]
  defp changes(false), do: [id_cards_enabled: false, every_member_card: false]
end
