defmodule App.ViewData.FilesTab do
  @moduledoc """
  A record's Files tab (#1184): the choices in its address, the counts, and the files
  it shows. Every function but `load/4` is pure.

  The address holds `kind` (`photos` or `documents`), `sort` (RecordFile.sorts/0),
  `access` (`members` or `admins`, a team admin's alone), and `view` (`list`), each left
  out at its start. A value the tab doesn't know is its start.
  """

  alias App.Model.RecordFile

  @kinds %{"photos" => :photo, "documents" => :document}
  @accesses ~w(members admins)
  # Grid's Sort by. List sorts by its headers, which take every sort.
  @grid_sorts ~w(added- added name size-)

  @doc "The sorts Grid's menu offers, as `{label, sort}`."
  def grid_sorts,
    do: [{"Newest", "added-"}, {"Oldest", "added"}, {"Name", "name"}, {"Largest", "size-"}]

  @doc """
  The tab's choices from its address: `%{kind:, sort:, access:, view:}`. `access` is nil
  for anyone but a team admin, whatever the address says.
  """
  def options(params, team_admin?) do
    %{
      kind: if(params["kind"] in Map.keys(@kinds), do: params["kind"]),
      sort: if(params["sort"] in RecordFile.sorts(), do: params["sort"], else: "added-"),
      access: if(team_admin? and params["access"] in @accesses, do: params["access"]),
      view: if(params["view"] == "list", do: :list, else: :grid)
    }
  end

  @doc """
  The sort the files show in: the address's, except in Grid, where a sort only List
  offers shows newest first, so the menu never names an order the files aren't in.
  """
  def shown_sort(%{view: :grid, sort: sort}) when sort not in @grid_sorts, do: "added-"
  def shown_sort(%{sort: sort}), do: sort

  @doc "The address's query with `changes` made, leaving out each choice at its start."
  def query(options, changes \\ []) do
    options = Enum.into(changes, options)

    [kind: options.kind, sort: options.sort, access: options.access, view: options.view]
    |> Enum.reject(fn {name, value} -> start?(name, value) end)
  end

  defp start?(:sort, "added-"), do: true
  defp start?(:view, :grid), do: true
  defp start?(_name, value), do: value == nil

  @doc "The files that Access leaves, for the counts and the list."
  def by_access(files, %{access: "members"}), do: Enum.reject(files, & &1.admins_only)
  def by_access(files, %{access: "admins"}), do: Enum.filter(files, & &1.admins_only)
  def by_access(files, _options), do: files

  @doc "The counts over the tab: `%{all:, photos:, documents:}`, of the files Access leaves."
  def counts(files) do
    photos = Enum.count(files, &(&1.kind == :photo))
    %{all: length(files), photos: photos, documents: length(files) - photos}
  end

  @doc "The files the tab shows: Access's, of the kind picked, in the order shown."
  def shown(files, options, added_by) do
    files
    |> by_access(options)
    |> by_kind(options)
    |> RecordFile.sort(shown_sort(options), added_by)
  end

  defp by_kind(files, %{kind: nil}), do: files
  defp by_kind(files, %{kind: kind}), do: Enum.filter(files, &(&1.kind == @kinds[kind]))

  @doc """
  Everything the tab shows of the activity's files `viewer` sees: `%{files:, shown:,
  counts:}`, where `files` is every file they see, newest first, and `shown` what the
  tab's choices leave.
  """
  def load(activity, viewer, options, added_by) do
    files = RecordFile.for_activity(activity, viewer)

    %{
      files: files,
      shown: shown(files, options, added_by),
      counts: files |> by_access(options) |> counts()
    }
  end
end
