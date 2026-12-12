defmodule App.Model.MemberPhoto do
  use App, :model

  alias App.Accounts.User
  alias App.Adapter.FileStore
  alias App.Field.TrimmedString
  alias App.Model.Member
  alias App.Model.MemberPhoto
  alias App.Model.Team
  alias App.Repo

  # A photo a member added of themselves (#1029). It waits until a team admin accepts
  # it, which makes it the member's photo (SetMemberPhoto), or declines it, with a
  # message the member sees if they write one. While it waits the row keeps where the
  # member placed it: `turns`, quarter turns clockwise, and the square `x`, `y`, `side`,
  # as Service.MemberPhoto reads them. The photo as taken, `width` × `height`, is in the
  # file store under `files_token` (docs/files.md), already a JPEG with its metadata gone
  # (Service.MemberPhoto.prepare/1), and only while the photo waits. The row stays, with
  # who decided and when.
  #
  # With Clean up (#1031) the store keeps the cleaned-up photo too, `cleaned_width` ×
  # `cleaned_height`, and `clean_up` is whether the Clean up switch was on: on, the
  # cleaned-up photo is the ID photo as it is, and off, the square is placed on the photo
  # as taken.
  schema "member_photos" do
    belongs_to :team, Team
    belongs_to :member, Member
    belongs_to :decided_by_user, User
    field :files_token, :string, redact: true
    field :status, Ecto.Enum, values: [:waiting, :accepted, :declined], default: :waiting
    field :width, :integer
    field :height, :integer
    field :turns, :integer, default: 0
    field :x, :float, default: 0.5
    field :y, :float, default: 0.5
    field :side, :float, default: 1.0
    field :clean_up, :boolean, default: false
    field :cleaned_width, :integer
    field :cleaned_height, :integer
    # The team admin's own words for the member, or nil.
    field :decline_message, TrimmedString, redact: true
    field :decided_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec)
  end

  @doc """
  Where the photo is placed, as Service.MemberPhoto.placement/1 gives it, on the photo
  the member's switch showed: the whole of a cleaned-up one (#1181).
  """
  def placed(%MemberPhoto{turns: turns, x: x, y: y, side: side} = photo),
    do: photo |> shape() |> Service.MemberPhoto.placed_on({turns, %{x: x, y: y, side: side}})

  @doc "Whether the photo has a cleaned-up copy: Clean up answered when it was added."
  def cleaned?(%MemberPhoto{cleaned_width: width}), do: is_integer(width)

  @doc """
  Which of the photo's two files the square is placed on with the Clean up switch at
  `clean_up?`: `:cleaned`, or `:taken` with the switch off or no cleaned-up copy.
  """
  def shape(%MemberPhoto{} = photo, clean_up?),
    do: if(clean_up? and cleaned?(photo), do: :cleaned, else: :taken)

  @doc """
  The file the member's own switch showed. `:cleaned` is finished (#1181): a team admin
  accepts it whole, and nothing offers to fix its framing.
  """
  def shape(%MemberPhoto{clean_up: clean_up?} = photo), do: shape(photo, clean_up?)

  @doc "Where one of the photo's files is in the store, `:taken` or `:cleaned`."
  def file_key(%MemberPhoto{team_id: team_id, files_token: token}, shape)
      when shape in [:taken, :cleaned],
      do: FileStore.key(:teams, team_id, :member_photo, token, "#{shape}.jpg")

  @doc "The `{width, height}` of one of the photo's files, `:taken` or `:cleaned`."
  def size(%MemberPhoto{width: width, height: height}, :taken), do: {width, height}

  def size(%MemberPhoto{cleaned_width: width, cleaned_height: height}, :cleaned),
    do: {width, height}

  @doc "A team admin's decline, with `message`, their own words for the member, or nil."
  def decline_changeset(%MemberPhoto{} = photo, message, %User{} = user, now) do
    photo
    |> cast(%{decline_message: message}, [:decline_message])
    |> change(status: :declined, decided_by_user_id: user.id, decided_at: now)
    |> validate_length(:decline_message, max: 300, message: "Keep it under 300 characters.")
  end

  @doc """
  Runs `fun` while nothing else changes the member's waiting photo: the member adding
  another, an accept, or a decline. An accept holds it while the photo is sent. Take it
  before a transaction, never inside one, as SaveCertificate.locked/2 says.
  """
  def locked(member_id, fun) when is_integer(member_id),
    do: :global.trans({{MemberPhoto, member_id}, self()}, fun)

  @doc "The member's photo that waits for a team admin, or nil. A member has at most one."
  def waiting_for_member(%Member{} = member) do
    MemberPhoto
    |> where([p], p.team_id == ^member.team_id and p.member_id == ^member.id)
    |> where([p], p.status == :waiting)
    |> order_by([p], desc: p.id)
    |> limit(1)
    |> Repo.one()
  end

  @doc """
  The member's declined photo they have yet to answer, or nil: the last one they added,
  when a team admin declined it and nobody has set their photo since. Adding another
  answers it, and so does a team admin's own Add a photo.
  """
  def declined_for_member(%Member{} = member) do
    latest =
      MemberPhoto
      |> where([p], p.team_id == ^member.team_id and p.member_id == ^member.id)
      |> order_by([p], desc: p.id)
      |> limit(1)
      |> preload(:decided_by_user)
      |> Repo.one()

    if latest && unanswered?(latest, member.photo_changed_at), do: latest
  end

  @doc """
  Pure. Whether a member's last photo is a decline they have yet to answer:
  `photo_changed_at` is when SAR Duty last set their photo, or nil.
  """
  def unanswered?(%MemberPhoto{status: :declined}, nil), do: true

  def unanswered?(%MemberPhoto{status: :declined, decided_at: decided_at}, changed_at),
    do: DateTime.before?(changed_at, decided_at)

  def unanswered?(%MemberPhoto{}, _changed_at), do: false

  @doc """
  Whether `member` has a photo waiting for a team admin: their ID card tab's count. Only a
  counted, current member's, as Members with a photo waiting lists them.
  """
  def waiting?(%Team{} = team, %Member{id: member_id}, now),
    do: team |> waiting_query(now) |> where([p], p.member_id == ^member_id) |> Repo.exists?()

  @doc "The ids of the team's members with a photo that waits: they added one already."
  def waiting_member_ids_query(%Team{id: team_id}) do
    MemberPhoto
    |> where([p], p.team_id == ^team_id and p.status == :waiting)
    |> select([p], p.member_id)
  end

  defp waiting_query(%Team{id: team_id}, now) do
    members =
      Member
      |> where([m], m.team_id == ^team_id)
      |> Member.counted_query()
      |> Member.current_query(now)
      |> select([m], m.id)

    MemberPhoto
    |> where([p], p.team_id == ^team_id and p.status == :waiting)
    |> where([p], p.member_id in subquery(members))
  end
end
