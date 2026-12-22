defmodule App.ViewModel.OnCallFilterViewModel do
  @moduledoc """
  The On call page's filter (#1267): a group, by its local id. Another team's group is
  kept, and finds nobody. One that isn't a number filters nothing.
  """
  use App, :view_model

  @primary_key false
  embedded_schema do
    field :group, :integer
  end

  # A field that doesn't cast, such as `group=abc`, stays out of the changes.
  def validate(params), do: %__MODULE__{} |> cast(params, [:group]) |> apply_changes()
end
