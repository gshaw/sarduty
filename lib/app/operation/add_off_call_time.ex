defmodule App.Operation.AddOffCallTime do
  @moduledoc """
  Adds off call time for a member (#1267). A team with on call in D4H gets it there too
  (App.Operation.MatchOffCall), and with D4H down it is saved all the same.

  `who` is `:team_admin`, who adds anyone's, or the `Member` logged in, who adds their
  own. `fields` are from App.ViewModel.OffCallTimeFormViewModel, already checked.

  `{:ok, time}`, `{:error, reason}` from `App.Model.OnCall.check_by/4`, or `:gone` for a
  member the team does not have.
  """

  alias App.Accounts.User
  alias App.Model.OffCallTime
  alias App.Model.OnCall
  alias App.Model.Team
  alias App.Operation.MatchOffCall
  alias App.Repo

  def call(%Team{} = team, member_id, fields, who, %User{} = user, now \\ DateTime.utc_now()) do
    MatchOffCall.save(team, member_id, user, now, fn team, member ->
      with :ok <- OnCall.check_by(team, member, who, now) do
        %OffCallTime{
          type: :off,
          team_id: team.id,
          member_id: member.id,
          created_by_user_id: user.id,
          changed_at: DateTime.truncate(now, :second)
        }
        |> struct!(fields)
        |> Repo.insert()
      end
    end)
  end
end
