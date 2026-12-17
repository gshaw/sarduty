defmodule Service.Like do
  @moduledoc """
  Text matched with LIKE in any case, the same on SQLite and Postgres. SQLite's LIKE
  ignores case and has no escape character; Postgres's does neither. So both sides are
  lowered in SQL, and every pattern says its escape.
  """

  @doc """
  Whether a column is like `pattern`, in any case, in an Ecto query that imports
  `Ecto.Query`: `where([a], like_any_case(a.title, ^pattern))`. Build the pattern with
  `escape/1` or `wildcards/1`.
  """
  defmacro like_any_case(field, pattern) do
    quote do: fragment("lower(?) LIKE lower(?) ESCAPE '\\'", unquote(field), unquote(pattern))
  end

  @doc "Text for a pattern, with a typed %, _, or backslash matched as itself."
  def escape(text), do: String.replace(text, ["\\", "%", "_"], &("\\" <> &1))

  @doc "Text for a pattern, with a typed % or _ a wildcard and a backslash matched as itself."
  def wildcards(text), do: String.replace(text, "\\", "\\\\")
end
