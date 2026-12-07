defmodule Service.Email do
  @moduledoc """
  An email as SAR Duty compares them: trimmed and in lowercase, so two spellings of one
  address match. `normalize/1` is for a value in Elixir, `normalized_email/1` for a column
  in a query. Compare one with the other, never a bare column.
  """

  @doc "The email trimmed and in lowercase. `\"\"` for nil."
  def normalize(nil), do: ""
  def normalize(email) when is_binary(email), do: email |> String.trim() |> String.downcase()

  @doc """
  An email column trimmed and in lowercase, in an Ecto query that imports `Ecto.Query`:
  `where([m], normalized_email(m.email) == ^Service.Email.normalize(email))`.
  """
  defmacro normalized_email(field) do
    quote do: fragment("lower(trim(?))", unquote(field))
  end
end
