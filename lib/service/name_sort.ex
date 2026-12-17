defmodule Service.NameSort do
  @moduledoc """
  The order names go in a list, A to Z as people read it: case doesn't count, and a
  number sorts by its value, so Radio 2 comes before Radio 10 and APX 900 before APX 6000.
  Teams number their equipment, so every list of it sorts this way. SQL can't: a query
  that needs it reads its rows, then sorts them here.
  """

  @doc "What to sort a name by."
  def key(name) do
    ~r/\d+/
    |> Regex.split(String.downcase(name || ""), include_captures: true)
    |> Enum.map(&if(&1 =~ ~r/^\d+$/, do: String.to_integer(&1), else: &1))
  end

  @doc "Records with a `title` and an `id`, by title. The id keeps two with one title in order."
  def by_title(records), do: Enum.sort_by(records, &{key(&1.title), &1.id})
end
