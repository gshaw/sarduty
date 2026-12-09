defmodule App.Model.PhotoAsk do
  use App, :model

  alias App.Accounts.User
  alias App.Model.Member
  alias App.Model.PhotoAsk
  alias App.Model.Team
  alias App.Repo

  # A team admin asking a member for a photo (#1030): who asked and when.
  # It is open until the member's photo is added, by them or a team admin, which sets
  # `closed_at`. A member has one open ask: asking again moves its date and sends another
  # email. `email_status` is how the last email went, for its job,
  # App.Worker.SendPhotoAskWorker. A decline asks for another photo (#1028): `declined`,
  # so its email says the photo was declined, until a team admin asks again.
  schema "photo_asks" do
    belongs_to :team, Team
    belongs_to :member, Member
    belongs_to :asked_by_user, User
    # A decline's own words, in its email (#1028). Nil on a team admin's ask.
    field :message, :string, redact: true
    field :declined, :boolean, default: false
    field :asked_at, :utc_datetime_usec
    field :closed_at, :utc_datetime_usec
    field :email_status, Ecto.Enum, values: [:queued, :sent, :failed], default: :queued
    timestamps(type: :utc_datetime_usec)
  end

  @doc "The member's open ask, with who asked, or nil."
  def open_for_member(%Member{} = member) do
    PhotoAsk
    |> where([a], a.team_id == ^member.team_id and a.member_id == ^member.id)
    |> where([a], is_nil(a.closed_at))
    |> preload(:asked_by_user)
    |> Repo.one()
  end

  @doc "The team's asks a plan reads: each open one, and each made after `since`."
  def open_or_since(%Team{} = team, since) do
    PhotoAsk
    |> where([a], a.team_id == ^team.id)
    |> where([a], is_nil(a.closed_at) or a.asked_at > ^since)
    |> Repo.all()
  end

  @doc """
  An open ask with its team, member, and who asked, or nil once it closes or is gone.
  The member is found through the ask's team.
  """
  def get_open(id) do
    PhotoAsk
    |> join(:inner, [a], t in assoc(a, :team))
    |> join(:inner, [a, t], m in assoc(a, :member), on: m.team_id == t.id)
    |> where([a], a.id == ^id and is_nil(a.closed_at))
    |> preload([a, t, m], [:asked_by_user, team: t, member: m])
    |> Repo.one()
  end

  @doc "Closes `ask`, and says whether it was still open: its link adds one photo."
  def close(%PhotoAsk{id: id}, now) do
    {closed, _rows} =
      PhotoAsk
      |> where([a], a.id == ^id and is_nil(a.closed_at))
      |> Repo.update_all(set: [closed_at: now, updated_at: now])

    closed == 1
  end

  @doc "Closes the member's open ask, if they have one: their photo was added."
  def close_for_member(%Member{} = member, now) do
    PhotoAsk
    |> where([a], a.team_id == ^member.team_id and a.member_id == ^member.id)
    |> where([a], is_nil(a.closed_at))
    |> Repo.update_all(set: [closed_at: now, updated_at: now])

    :ok
  end

  @doc "Stores how the ask's email went."
  def set_email_status!(%PhotoAsk{} = ask, status),
    do: ask |> change(email_status: status) |> Repo.update!()
end
