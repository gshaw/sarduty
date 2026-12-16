defmodule App.Model.EquipmentBatchPhoto do
  use App, :model

  alias App.Accounts.User
  alias App.Adapter.FileStore
  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentBatchPhoto
  alias App.Model.Team

  # A photo of a draft (#1224), in the file store under `file_token` until D4H has it. The
  # first by `position` is the item's picture in D4H. `state` is the virus check's:
  # `:checking` shows to nobody, and `:refused` has no file left. `title` is what D4H
  # files it under, fixed when its item goes, so a retry finds a photo D4H already has.
  schema "equipment_batch_photos" do
    belongs_to :team, Team
    belongs_to :equipment_batch, EquipmentBatch
    belongs_to :equipment_batch_item, EquipmentBatchItem
    belongs_to :user, User
    field :file_token, :string
    field :position, :integer
    field :state, Ecto.Enum, values: [:checking, :ready, :refused]
    field :title, :string
    field :outcome, Ecto.Enum, values: EquipmentBatch.outcomes(), default: :unsent
    field :d4h_document_id, :integer
    field :failure, :string
    belongs_to :change_set_row, ChangeSetRow
    timestamps(type: :utc_datetime_usec)
  end

  @variants [:original, :show, :tile]

  def variants, do: @variants

  def key(%EquipmentBatchPhoto{team_id: team_id, file_token: token}, variant)
      when variant in @variants,
      do: FileStore.key(:teams, team_id, :batch_photo, token, "#{variant}.jpeg")

  def keys(%EquipmentBatchPhoto{} = photo), do: Enum.map(@variants, &key(photo, &1))
end
