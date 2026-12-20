defmodule App.Model.EquipmentBatchSetup do
  use App, :model

  alias App.Field.TrimmedString
  alias App.Model.ChangeSetRow
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchSetup
  alias App.Model.Team

  # Something a batch adds to D4H before its items (#1224): the place it starts at, a
  # group, or a category. D4H calls a group an equipment category and a category an
  # equipment kind, and files each kind under one. A new category's group is one the
  # batch adds (`group`) or one of D4H's (`group_d4h_id`, with its title). `title_key`
  # is the title ignoring case and spaces at the ends, once a batch for its kind.
  schema "equipment_batch_setups" do
    belongs_to :team, Team
    belongs_to :equipment_batch, EquipmentBatch
    field :kind, Ecto.Enum, values: [:place, :group, :category]
    field :title, TrimmedString
    field :title_key, :string
    field :item_type, :string
    belongs_to :group, EquipmentBatchSetup
    field :group_d4h_id, :integer
    field :group_title, :string
    field :outcome, Ecto.Enum, values: EquipmentBatch.outcomes(), default: :unsent
    field :d4h_id, :integer
    field :failure, :string
    belongs_to :change_set_row, ChangeSetRow
    timestamps(type: :utc_datetime_usec)
  end

  @doc "How titles match: ignoring case and spaces at the ends."
  def title_key(title), do: (title || "") |> String.trim() |> String.downcase()
end
