defmodule App.Model.EquipmentLabelRun do
  use App, :model

  alias App.Accounts.User
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentLabel
  alias App.Model.EquipmentLabelRun
  alias App.Model.Team
  alias App.Repo

  # The prefix and first number are kept as typed, for the next print to carry on from.
  schema "equipment_label_runs" do
    belongs_to :team, Team
    belongs_to :user, User
    field :prefix, :string
    field :first_number, :string
    has_many :labels, EquipmentLabel, preload_order: [asc: :id]
    timestamps(type: :utc_datetime_usec)
  end

  def get_all(%Team{} = team) do
    EquipmentLabelRun
    |> where([r], r.team_id == ^team.id)
    |> order_by([r], desc: r.inserted_at, desc: r.id)
    |> preload([:labels, :user])
    |> Repo.all()
  end

  def find!(%Team{} = team, id) do
    EquipmentLabelRun
    |> Repo.get_by!(id: id, team_id: team.id)
    |> Repo.preload(:labels)
  end

  @doc """
  How many of each run's codes one of the team's items has now, of any status, by run
  id. A run with none is left out.
  """
  def on_items_counts(%Team{} = team) do
    query =
      from l in EquipmentLabel,
        join: i in EquipmentItem,
        on: i.team_id == l.team_id and fragment("lower(trim(?))", i.barcode) == l.code_key,
        where: l.team_id == ^team.id,
        group_by: l.equipment_label_run_id,
        select: {l.equipment_label_run_id, count(l.id, :distinct)}

    query |> Repo.all() |> Map.new()
  end

  def codes(%EquipmentLabelRun{labels: labels}), do: Enum.map(labels, & &1.code)
end
