defmodule App.Model.EquipmentBatchMember do
  use App, :model

  alias App.Model.EquipmentBatch
  alias App.Model.Member
  alias App.Model.Team
  alias App.Repo

  # A member who may add to a batch (#1224). Team admins may without being one.
  schema "equipment_batch_members" do
    belongs_to :team, Team
    belongs_to :equipment_batch, EquipmentBatch
    belongs_to :member, Member
  end

  @doc """
  The members a batch can ask, by name: those who log in on the team now, as
  Member.get_logins/2 finds them, so never one who is retiring or has left, or who shares
  an email with another. Nor one marked not a person. None with member logins off.
  """
  def candidates(%Team{member_logins: false}, _now), do: []

  def candidates(%Team{} = team, now) do
    team
    |> candidates_query(now)
    |> Repo.all()
    |> Enum.group_by(&Service.Email.normalize(&1.email))
    |> Enum.flat_map(fn {_email, members} ->
      if match?([_one], members), do: members, else: []
    end)
    |> Enum.reject(& &1.not_a_person)
    |> Enum.sort_by(&{&1.name, &1.id})
  end

  defp candidates_query(team, now) do
    Member
    |> where([m], m.team_id == ^team.id and not is_nil(m.email) and m.email != "")
    |> Member.good_standing_query(now)
  end
end
