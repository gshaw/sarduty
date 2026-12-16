defmodule App.Model.CheckAnswer do
  use App, :model

  alias App.Model.Check
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentProblem
  alias App.Model.Team

  # One heading or line of a check (#407), as it read when the check was saved, with its
  # answer. A Problem answer names the problem it reported: the one it opened, or one
  # already open on that line. `out_of_service` is whether its box asked to take the item
  # out of service. A contents line (Here or Missing) keeps the item it listed, which a
  # Missing answer's problem is keyed by, and `label`, the barcode the check gave it. An
  # Also here line keeps the item found, and a Not in D4H line its name and label.
  schema "check_answers" do
    belongs_to :team, Team
    belongs_to :check, Check
    field :position, :integer
    field :heading, :boolean, default: false
    field :text, :string

    field :answer, Ecto.Enum,
      values: [:ok, :problem, :skip, :here, :missing, :also_here, :not_in_d4h]

    field :note, :string, redact: true
    field :out_of_service, :boolean, default: false
    field :label, :string
    belongs_to :equipment_problem, EquipmentProblem
    belongs_to :contents_item, EquipmentItem
  end

  @problems [:problem, :missing, :also_here, :not_in_d4h]

  @doc "The answers that found a problem."
  def problem_answers, do: @problems
end
