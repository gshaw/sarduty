defmodule App.Operation.DeclineMemberPhoto do
  @moduledoc """
  A team admin declines a photo a member added (#1029), with a message in their own words
  if they like (#1028). The decline asks the member for another photo by email
  (AskForPhoto.ask_after_decline/5): the email says the photo was declined, with the
  message and a link to add another with no login, so a member who added it from an
  email's link hears too. One with no email sees it on their Dashboard and Your
  membership, and one nobody asks, who is retiring, retired, or not a person, is not
  asked. SAR Duty deletes its copy of the photo; the row stays, with who declined it and
  when. Nothing reaches the team's records.
  """

  alias App.Accounts.User
  alias App.Model.Member
  alias App.Model.MemberPhoto
  alias App.Model.Team
  alias App.Operation.AddOwnPhoto
  alias App.Operation.AskForPhoto
  alias App.Repo

  @doc """
  `{:ok, member_photo}`, `{:error, changeset}` with too long a message, or
  `{:error, :decided}` once it is accepted, declined, or replaced by the member.
  """
  def call(%Team{} = team, %MemberPhoto{team_id: team_id} = photo, message, user, now)
      when team_id == team.id and is_struct(user, User) do
    decline = fn -> decline(team, photo, message, user, now) end

    MemberPhoto.locked(photo.member_id, fn ->
      with {:ok, declined} <- Repo.transaction(decline) do
        AddOwnPhoto.delete_files(declined)
        {:ok, declined}
      end
    end)
  end

  # Inside the transaction: an error rolls it back, and is what `call/5` returns.
  defp decline(team, photo, message, user, now) do
    with %MemberPhoto{status: :waiting} = current <-
           Repo.get_by(MemberPhoto, id: photo.id, team_id: team.id),
         {:ok, declined} <-
           current
           |> MemberPhoto.decline_changeset(message, user, now)
           |> Repo.update() do
      member = Repo.get_by!(Member, id: declined.member_id, team_id: team.id)
      AskForPhoto.ask_after_decline(member, team, user, declined.decline_message, now)
      declined
    else
      {:error, changeset} -> Repo.rollback(changeset)
      _decided -> Repo.rollback(:decided)
    end
  end
end
