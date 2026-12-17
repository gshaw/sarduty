defmodule App.Operation.RenameFile do
  @moduledoc """
  Renames one file: a manual keeps its download's name, such as
  `dac-hs1-en-operating-guide-english.pdf`, until someone gives it one people know. Only
  the name changes. Its ending stays, since the bytes are still what they were, and so
  does its address, so a link to it still works. Whoever may delete the file may rename
  it (`App.Operation.DeleteFile.may?/2`).
  """

  alias App.Model.RecordFile
  alias App.Model.Team
  alias App.Operation.DeleteFile
  alias App.Repo

  @doc """
  Pure. A name as `{words, ending}`, what people change and what stays:
  `{"IMG_4127", ".jpeg"}`. The ending is "" for a name with none, such as "Rev. 2 manual".
  """
  def split(name) do
    case Regex.run(~r/\A(.+)(\.[^.\s]+)\z/su, name, capture: :all_but_first) do
      [words, ending] -> {words, ending}
      nil -> {name, ""}
    end
  end

  @doc """
  Pure. `name` with its words changed to `typed` and its ending kept: `{:ok, name}`, or
  `{:error, :blank}`. The ending typed too, in any case, counts once.
  """
  def plan(name, typed) do
    {_words, ending} = split(name)

    words =
      typed
      |> String.trim()
      |> String.replace(~r/#{Regex.escape(ending)}\z/iu, "")
      |> String.trim()

    if words == "", do: {:error, :blank}, else: {:ok, words <> ending}
  end

  @doc """
  Renames the file to `typed`, as plan/2 reads it, looked up again through `team`.
  `{:ok, file}`, or `{:error, reason}`: `:blank`, `:not_yours` for someone
  DeleteFile.may?/2 refuses, or `:not_found`.
  """
  def call(%Team{id: team_id}, %RecordFile{id: id}, typed, who) when is_binary(typed) do
    with %RecordFile{} = file <- Repo.get_by(RecordFile, id: id, team_id: team_id),
         true <- DeleteFile.may?(file, who),
         {:ok, name} <- plan(file.name, typed) do
      {:ok, file} = file |> RecordFile.name_changeset(name) |> Repo.update()
      RecordFile.changed(file)
      {:ok, file}
    else
      nil -> {:error, :not_found}
      false -> {:error, :not_yours}
      error -> error
    end
  end

  def error_text(:blank), do: "Enter a name"
  def error_text(:not_yours), do: "You cannot rename this file."
  def error_text(:not_found), do: "This file was deleted."
end
