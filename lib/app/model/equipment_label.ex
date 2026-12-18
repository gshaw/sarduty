defmodule App.Model.EquipmentLabel do
  use App, :model

  alias App.Lock
  alias App.Model.EquipmentBatchItem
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
  barcode of each of its items, lost and retired too, and of each draft in a batch.
  """
  def taken_keys(team_id) do
    reserved =
      from l in EquipmentLabel, where: l.team_id == ^team_id, select: l.code_key

    barcodes =
      from i in EquipmentItem,
        where: i.team_id == ^team_id and not is_nil(i.barcode),
        select: i.barcode

    codes = Repo.all(barcodes) ++ EquipmentBatchItem.barcodes(team_id)
    MapSet.new(Repo.all(reserved) ++ Enum.map(codes, &EquipmentItem.code_key/1))
  end

  @doc """
  Holds the team's codes until the transaction ends, so a second print, or a draft's
  barcode in a batch, waits on either server and then skips the first's codes. The unique
  indexes on `code_key` refuse a shared code even without it.
  """
  def hold!(team_id), do: Lock.hold!("equipment_labels:#{team_id}")

  @doc "Those of `codes` the team has reserved, as they were read."
  def reserved(team_id, codes) do
    keys = Enum.map(codes, &EquipmentItem.code_key/1)

    labels =
      from l in EquipmentLabel,
        where: l.team_id == ^team_id and l.code_key in ^keys,
        select: l.code_key

    reserved = Repo.all(labels)
    Enum.filter(codes, &(EquipmentItem.code_key(&1) in reserved))
  end
end
