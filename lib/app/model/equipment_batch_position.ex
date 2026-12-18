defmodule App.Model.EquipmentBatchPosition do
  use App, :model

  alias App.Accounts.User
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentBatchPosition
  alias App.Model.Team
  alias App.Repo

  # Where a person last worked in a batch (#1224), so it opens there again: a draft, an
  # item the team has, by D4H's id, or neither for the start.
  schema "equipment_batch_positions" do
    belongs_to :team, Team
    belongs_to :equipment_batch, EquipmentBatch
    belongs_to :user, User
    belongs_to :equipment_batch_item, EquipmentBatchItem
    field :d4h_equipment_id, :integer
  end

  def get(%EquipmentBatch{} = batch, %User{} = user) do
    case Repo.get_by(EquipmentBatchPosition, equipment_batch_id: batch.id, user_id: user.id) do
      %{equipment_batch_item_id: id} when is_integer(id) -> {:draft, id}
      %{d4h_equipment_id: id} when is_integer(id) -> {:item, id}
      _start -> :start
    end
  end

  def put!(%EquipmentBatch{} = batch, %User{} = user, place) do
    fields =
      case place do
        :start -> [equipment_batch_item_id: nil, d4h_equipment_id: nil]
        {:draft, id} -> [equipment_batch_item_id: id, d4h_equipment_id: nil]
        {:item, id} -> [equipment_batch_item_id: nil, d4h_equipment_id: id]
      end

    %EquipmentBatchPosition{
      team_id: batch.team_id,
      equipment_batch_id: batch.id,
      user_id: user.id
    }
    |> struct!(fields)
    |> Repo.insert!(
      on_conflict: [set: fields],
      conflict_target: [:equipment_batch_id, :user_id]
    )
  end
end
