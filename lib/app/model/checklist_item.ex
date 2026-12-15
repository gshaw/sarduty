defmodule App.Model.ChecklistItem do
  use App, :model

  alias App.Model.Checklist
  alias App.Model.EquipmentItem
  alias App.Model.Team

  schema "checklist_items" do
    belongs_to :team, Team
    belongs_to :checklist, Checklist
    belongs_to :equipment_item, EquipmentItem
  end
end
