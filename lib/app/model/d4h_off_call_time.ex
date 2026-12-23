defmodule App.Model.D4HOffCallTime do
  use Ecto.Schema

  alias App.Adapter.D4H

  # One time in App.Model.D4HOffCallList: a D4H duty, by its hours. Its note is here only
  # to tell when someone changes it in D4H.
  @primary_key false
  embedded_schema do
    field :type, Ecto.Enum, values: [:off, :on]
    field :starts_at, :utc_datetime
    field :ends_at, :utc_datetime
    field :note, :string, redact: true
    field :d4h_repeat_id, :integer
  end

  def build(%D4H.Duty{} = duty),
    do: struct!(__MODULE__, Map.take(duty, [:type, :starts_at, :ends_at, :note, :d4h_repeat_id]))
end
