defmodule App.Model.EquipmentLabel do
  use App, :model

  alias App.Model.EquipmentItem
  alias App.Model.EquipmentLabel
  alias App.Model.EquipmentLabelRun
  alias App.Model.Team
  alias App.Repo

  # `code_key` is EquipmentItem.code_key/1 of the code, unique on the team.
  schema "equipment_labels" do
    belongs_to :team, Team
    belongs_to :equipment_label_run, EquipmentLabelRun
    field :code, :string
    field :code_key, :string
  end

  @doc """
  The keys of every code the team can't print again: those it has reserved, and the
  barcode of each of its items, lost and retired too.
  """
  def taken_keys(team_id) do
    reserved =
      from l in EquipmentLabel, where: l.team_id == ^team_id, select: l.code_key

    barcodes =
      from i in EquipmentItem,
        where: i.team_id == ^team_id and not is_nil(i.barcode),
        select: i.barcode

    MapSet.new(Repo.all(reserved) ++ Enum.map(Repo.all(barcodes), &EquipmentItem.code_key/1))
  end
end
