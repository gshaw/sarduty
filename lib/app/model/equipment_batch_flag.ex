defmodule App.Model.EquipmentBatchFlag do
  use App, :model

  alias App.Accounts.User
  alias App.Model.EquipmentBatch
  alias App.Model.Team

  # An item the team has, found somewhere other than where the copy has it while a batch
  # was recorded (#1224). It's never sent: a team admin moves it in D4H. `recorded_place`
  # and `found_place` are the words for both places as they were then.
  schema "equipment_batch_flags" do
    belongs_to :team, Team
    belongs_to :equipment_batch, EquipmentBatch
    belongs_to :user, User
    field :d4h_equipment_id, :integer
    field :title, :string
    field :code, :string
    field :recorded_place, :string
    field :found_place, :string
    timestamps(type: :utc_datetime_usec)
  end
end
