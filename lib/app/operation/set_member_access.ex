defmodule App.Operation.SetMemberAccess do
  @moduledoc """
  A member's access to SAR Duty Records, taken away with Remove access on a retiring
  member's page, or given back when they rejoin (docs/members.md#retiring). D4H sets
  access only in its web app, so ApplyEdit refuses a D4H team.
  """

  alias App.Accounts.User
  alias App.Model.ChangeSetRow
  alias App.Model.Member
  alias App.Model.Team
  alias App.Operation.ApplyEdit
  alias App.Repo

  @permissions %{member: 2, none: 4}

  @doc "`{:ok, member}`, or `{:error, text}` when Records refused."
  def call(%Team{} = team, %Member{team_id: team_id} = member, access, %User{} = user, now)
      when team_id == team.id do
    permission = Map.fetch!(@permissions, access)

    row = %ChangeSetRow{
      action: :update_member,
      member_id: member.id,
      d4h_record_id: member.d4h_member_id,
      old_value: %{"permission" => member.d4h_permission},
      new_value: %{"permission" => permission}
    }

    # Saved here too, since the sync ApplyEdit runs can fail and leave the old access.
    with {:ok, _d4h_member_id} <- ApplyEdit.call(team, user, row, now),
         do: {:ok, member |> Ecto.Changeset.change(d4h_permission: permission) |> Repo.update!()}
  end
end
