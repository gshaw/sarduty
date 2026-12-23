defmodule App.ViewModel.OnCallFilterViewModel do
  @moduledoc """
  The On call page's filter (#1267): a group, by its local id. Another team's group is
  kept, and finds nobody. One that isn't a number filters nothing. With `view`, the one
  that was open, it is where the form's Cancel goes back to.
  """
  use App, :view_model

  @primary_key false
  embedded_schema do
    field :view, Ecto.Enum, values: [:on, :off, :yours]
    field :group, :integer
  end

  def validate(params), do: %__MODULE__{} |> cast(params, [:view, :group]) |> apply_changes()

  @doc "The page's query for the filter, without what is blank."
  def query(%__MODULE__{view: view, group: group}),
    do: for({key, value} <- [view: view, group: group], value, do: {key, value})
end
