defmodule App.Model.D4HOffCallList do
  use App, :model

  alias App.Model.D4HOffCallList
  alias App.Model.D4HOffCallTime
  alias App.Model.Member
  alias App.Model.OffCallTime
  alias App.Model.Team
  alias App.Repo

  # What D4H had for one member the last time SAR Duty read their off call times (#1267).
  # App.Operation.MatchOffCall compares D4H with it to tell a change made in D4H from one
  # not sent yet, and pages compare a member's own times with it to say D4H does not have
  # one. A member with none has never been read. Only MatchOffCall writes it.
  #
  # `last_row_id` is the newest change set row the read had already seen: SAR Duty's own
  # writes after it can explain what changed. `interrupted` is set when D4H turns on call
  # off, and until the next read a time missing from D4H is not one someone deleted.
  schema "d4h_off_call_lists" do
    belongs_to :team, Team
    belongs_to :member, Member
    embeds_many :times, D4HOffCallTime, on_replace: :delete
    field :read_at, :utc_datetime
    field :last_row_id, :integer, default: 0
    field :interrupted, :boolean, default: false
    timestamps(type: :utc_datetime_usec)
  end

  def by_member(%Team{} = team) do
    D4HOffCallList
    |> where([l], l.team_id == ^team.id)
    |> Repo.all()
    |> Map.new(&{&1.member_id, &1})
  end

  def for_member(%Team{} = team, %Member{} = member),
    do: Repo.get_by(D4HOffCallList, team_id: team.id, member_id: member.id)

  @doc """
  Whether a person changed the time here since D4H was last read for the member, as when
  D4H was down for the save. A save that reads D4H first has the same date as its read.
  """
  def changed_since?(%D4HOffCallList{} = last, %OffCallTime{changed_at: at}),
    do: at != nil and DateTime.after?(at, last.read_at)

  def changed_since?(nil, %OffCallTime{}), do: false

  def interrupt(%Team{} = team) do
    D4HOffCallList
    |> where([l], l.team_id == ^team.id and not l.interrupted)
    |> Repo.update_all(set: [interrupted: true, updated_at: DateTime.utc_now()])
  end
end
