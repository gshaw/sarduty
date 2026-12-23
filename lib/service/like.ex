defmodule Service.Like do
  @moduledoc """
  Text matched as people type it: in any case, and with accents aside, so "lefevre" finds
  Lefèvre. `fold/1` does it in Elixir and `fold_sql/1` in SQL, and assets/js/fold.js in the
  browser: change one, change all three. Every LIKE pattern says its escape.
  """

  # NFD splits an accented letter into the plain letter and marks, which these take off.
  @before "regexp_replace(normalize(lower("
  @after_text "), NFD), '[\\u0300-\\u036f]', '', 'g')"

  @doc "Text as a search compares it: lowercase, with no accents."
  def fold(text),
    do:
      text
      |> String.downcase()
      |> String.normalize(:nfd)
      |> String.replace(~r/[\x{0300}-\x{036f}]/u, "")

  @doc "SQL, as iodata, for `sql`'s text as `fold/1` gives it."
  def fold_sql(sql), do: [@before, sql, @after_text]

  @doc """
  Whether a column is like `pattern`, in any case and with accents aside, in an Ecto query
  that imports `Ecto.Query`: `where([a], like_any_case(a.title, ^pattern))`. Build the
  pattern with `escape/1` or `wildcards/1`.
  """
  defmacro like_any_case(field, pattern) do
    folded = @before <> "?" <> @after_text
    sql = folded <> " LIKE " <> folded <> " ESCAPE '\\'"
    quote do: fragment(unquote(sql), unquote(field), unquote(pattern))
  end

  @doc "Text for a pattern, with a typed %, _, or backslash matched as itself."
  def escape(text), do: String.replace(text, ["\\", "%", "_"], &("\\" <> &1))

  @doc "Text for a pattern, with a typed % or _ a wildcard and a backslash matched as itself."
  def wildcards(text), do: String.replace(text, "\\", "\\\\")
end
