defmodule App.Model.EquipmentBatch do
  use App, :model

  alias App.Accounts.User
  alias App.Adapter.D4H
  alias App.Field.TrimmedString
  alias App.Lock
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchFlag
  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentBatchMember
  alias App.Model.EquipmentBatchPhoto
  alias App.Model.EquipmentBatchSetup
  alias App.Model.Member
  alias App.Model.Team
  alias App.Repo

  # A batch of new equipment items (#1224), docs/equipment.md: a crew records a truck on
  # their phones, and a team admin sends it to D4H. Everything in it starts where it
  # starts: a place (`start_d4h_id` is D4H's location), an item (D4H's item), or a place
  # it adds first, which is an EquipmentBatchSetup. Ids are D4H's, so a refresh can't
  # break a batch. `version` goes up with each change to what would be sent, so a review
  # of an older one can't send.
  schema "equipment_batches" do
    belongs_to :team, Team
    belongs_to :user, User
    field :name, TrimmedString
    field :start_kind, Ecto.Enum, values: [:place, :item, :new_place]
    field :start_d4h_id, :integer
    field :start_title, TrimmedString
    field :status, Ecto.Enum, values: [:draft, :sending, :needs_attention, :sent], default: :draft
    field :version, :integer, default: 0
    # Why the last send put the batch back as it was, with nothing written.
    field :send_error, :string
    # When the last send's fresh copy was read. An item the copy first saw after it is one
    # the send may have added.
    field :sent_at, :utc_datetime_usec
    has_many :members, EquipmentBatchMember
    has_many :items, EquipmentBatchItem, preload_order: [asc: :id]
    has_many :setups, EquipmentBatchSetup, preload_order: [asc: :id]
    has_many :photos, EquipmentBatchPhoto, preload_order: [asc: :position, asc: :id]
    has_many :flags, EquipmentBatchFlag, preload_order: [asc: :id]
    timestamps(type: :utc_datetime_usec)
  end

  # How the write of a setup, an item, or a photo went. `:sending` is written before the
  # call, so one found with no send running is `:unknown`: D4H may have it.
  @outcomes [:unsent, :sending, :added, :refused, :unknown]

  def outcomes, do: @outcomes

  @doc "Whether the team has batches: its setting, and its records in D4H."
  def on?(%Team{} = team), do: Team.equipment_batches?(team) and not D4H.records?(team)

  @doc ~s(A batch's status as people read it: "Needs attention".)
  def status_label(:draft), do: "Draft"
  def status_label(:sending), do: "Sending"
  def status_label(:needs_attention), do: "Needs attention"
  def status_label(:sent), do: "Sent"

  @doc "The team's batches, newest first."
  def get_all(%Team{} = team) do
    EquipmentBatch
    |> where([b], b.team_id == ^team.id)
    |> order_by([b], desc: b.id)
    |> Repo.all()
  end

  @doc """
  The batch `who` may open, read now, or nil. `who` is `%{user:, member:, team_admin?:}`
  as the team's pages know them, checked again here, so someone who lost their login or
  their place in the crew since the page opened is out: a team admin who still manages
  the team, or a member in the batch who still logs in. `:admin` takes only a team admin.
  """
  def open(%Team{id: team_id}, who, id, role \\ :crew, now \\ DateTime.utc_now()) do
    with %Team{} = team <- Repo.get(Team, team_id),
         true <- on?(team),
         %EquipmentBatch{} = batch <- Repo.get_by(EquipmentBatch, id: id, team_id: team_id),
         true <- admin?(team, who, now) or (role == :crew and crew?(batch, who, now)) do
      batch
    else
      _refused -> nil
    end
  end

  @doc """
  Holds batch `id` until the transaction ends, so changes to it, and the claim of a send,
  go one at a time on either server. Take it before reading the batch.
  """
  def hold!(id), do: Lock.hold!("equipment_batch:#{id}")

  @doc "Whether `who` manages the team now, whatever the page they have open says."
  def admin?(_team, %{team_admin?: false}, _now), do: false
  def admin?(_team, %{user: %User{is_admin: true}}, _now), do: true
  def admin?(team, %{user: %User{email: email}}, now), do: Team.managed_by?(team, email, now)

  defp crew?(_batch, %{member: nil}, _now), do: false

  # `viewing_as` is a team admin reading as the member, who can't be told by their email.
  defp crew?(batch, %{viewing_as: %Member{id: id}, member: %Member{id: id}}, _now),
    do: in_crew?(batch, id)

  defp crew?(batch, %{user: %User{email: email}, member: %Member{id: id}}, now),
    do: in_crew?(batch, id) and Member.get_login(email, id, now) != nil

  defp in_crew?(batch, member_id),
    do:
      Repo.get_by(EquipmentBatchMember, equipment_batch_id: batch.id, member_id: member_id) != nil

  @doc "The batches `member` is asked to add to, by name, until their sending starts."
  def asked(%Team{} = team, %Member{} = member) do
    if on?(team) do
      EquipmentBatch
      |> join(:inner, [b], m in assoc(b, :members))
      |> where([b, m], b.team_id == ^team.id and m.team_id == ^team.id)
      |> where([b, m], m.member_id == ^member.id and b.status == :draft)
      |> order_by([b], asc: b.name, asc: b.id)
      |> Repo.all()
    else
      []
    end
  end

  @doc "The batch's PubSub topic: `{:batch_changed, batch_id}` after every change to it."
  def topic(%EquipmentBatch{id: id, team_id: team_id}), do: "team:#{team_id}:batch:#{id}"

  def changed(%EquipmentBatch{id: id} = batch),
    do: Phoenix.PubSub.broadcast(App.PubSub, topic(batch), {:batch_changed, id})

  def changeset(batch, params) do
    batch
    |> cast(params, [:name])
    |> validate_required([:name], message: "Enter a name.")
    |> validate_length(:name, max: 80)
  end
end
