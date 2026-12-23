defmodule App.Field.ISODate do
  @moduledoc """
  A date inside a list field. A list is a JSON column, which has no dates of its own, so
  each is kept as "2026-12-25".
  """
  use Ecto.Type

  def type, do: :string
  def cast(value), do: Ecto.Type.cast(:date, value)
  def load(value) when is_binary(value), do: Date.from_iso8601(value)
  def load(_value), do: :error
  def dump(%Date{} = date), do: {:ok, Date.to_iso8601(date)}
  def dump(_value), do: :error
end
