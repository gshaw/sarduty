defmodule App.Model.EquipmentBatchItem do
  use App, :model

  alias App.Accounts.User
  alias App.Field.TrimmedString
  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentBatchPhoto
  alias App.Model.EquipmentBatchSetup
  alias App.Model.Team
  alias App.Repo

  # A draft (#1224): an item a batch will add to D4H. It's inside another draft
  # (`parent`), an item the team has (`parent_d4h_id`, D4H's id), or, with neither, where
  # the batch starts. Its category is D4H's kind, one the batch adds, or not chosen yet.
  # `run` is shared by items added one after another with Save and scan more or Add
  # another like, which categories groups by. `code_key` is EquipmentItem.claim_key/1 of
  # the barcode, unique on the team, and nil once D4H has the item. `version` goes up
  # with each change to it, so a save of an older one is refused.
  schema "equipment_batch_items" do
    belongs_to :team, Team
    belongs_to :equipment_batch, EquipmentBatch
    belongs_to :parent, EquipmentBatchItem
    field :parent_d4h_id, :integer
    belongs_to :user, User
    field :title, TrimmedString
    field :d4h_kind_id, :integer
    belongs_to :category, EquipmentBatchSetup
    field :barcode, TrimmedString
    field :code_key, :string
    field :serial, TrimmedString
    field :quantity, :integer, default: 1
    field :brand, TrimmedString
    field :model, TrimmedString
    field :expires_on, :date
    field :notes, :string, redact: true
    field :packed, :boolean, default: false
    field :run, :string
    field :version, :integer, default: 1
    field :outcome, Ecto.Enum, values: EquipmentBatch.outcomes(), default: :unsent
    field :d4h_id, :integer
    field :failure, :string
    belongs_to :change_set_row, ChangeSetRow
    has_many :photos, EquipmentBatchPhoto, preload_order: [asc: :position, asc: :id]
    timestamps(type: :utc_datetime_usec)
  end

  @doc "Where a draft is, as App.ViewData.EquipmentBatchTree names places."
  def place(%EquipmentBatchItem{parent_id: id}) when is_integer(id), do: {:draft, id}
  def place(%EquipmentBatchItem{parent_d4h_id: id}) when is_integer(id), do: {:item, id}
  def place(%EquipmentBatchItem{}), do: :start

  @doc "The fields that put a draft in `place`."
  def place_fields(:start), do: [parent_id: nil, parent_d4h_id: nil]
  def place_fields({:draft, id}), do: [parent_id: id, parent_d4h_id: nil]
  def place_fields({:item, d4h_id}), do: [parent_id: nil, parent_d4h_id: d4h_id]

  @doc "Whether D4H doesn't have it and wasn't asked for it without an answer."
  def open?(%{outcome: outcome}), do: outcome in [:unsent, :refused]

  @doc "The team's draft with this barcode, in any batch that hasn't added it, or nil."
  def holding(team_id, claim_key, except) do
    EquipmentBatchItem
    |> where([i], i.team_id == ^team_id and i.code_key == ^claim_key)
    |> then(fn query -> if except, do: where(query, [i], i.id != ^except.id), else: query end)
    |> Repo.one()
  end

  @doc "The barcodes the team's drafts hold."
  def barcodes(team_id) do
    EquipmentBatchItem
    |> where([i], i.team_id == ^team_id and not is_nil(i.code_key))
    |> select([i], i.barcode)
    |> Repo.all()
  end
end
