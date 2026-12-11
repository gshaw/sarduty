defmodule App.Operation.SetFileAccess do
  @moduledoc """
  Turns Team admins only on or off for one file (#1184), from the switch on its page.
  On, members no longer see the file anywhere; off, every member does. Team admins only.
  """

  alias App.Model.Activity
  alias App.Model.RecordFile
  alias App.Model.Team
  alias App.Repo

  @doc """
  `{:ok, file}`, the file looked up again through `team`, or `{:error, :not_found}`.
  """
  def call(%Team{id: team_id}, %RecordFile{id: id}, admins_only) when is_boolean(admins_only) do
    case Repo.get_by(RecordFile, id: id, team_id: team_id) do
      nil -> {:error, :not_found}
      file -> file |> RecordFile.access_changeset(admins_only) |> Repo.update() |> tap(&changed/1)
    end
  end

  defp changed({:ok, %RecordFile{activity_id: id} = file}) when id != nil,
    do: Activity.changed(file.team_id, id)

  defp changed(_result), do: :ok
end
