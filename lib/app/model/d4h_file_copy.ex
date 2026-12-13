defmodule App.Model.D4HFileCopy do
  use App, :model

  alias App.Model.D4HFileCopy
  alias App.Model.Team
  alias App.Repo

  # A D4H document copied into Files (#1184 R48), or tried and not kept because SAR Duty
  # can't read it. It stays when the file goes, so a D4H file is copied once, ever.
  schema "d4h_file_copies" do
    belongs_to :team, Team
    field :d4h_document_id, :integer
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  @doc "The D4H document ids the team has copied, as a MapSet."
  def copied_ids(team_id) do
    D4HFileCopy
    |> where([c], c.team_id == ^team_id)
    |> select([c], c.d4h_document_id)
    |> Repo.all()
    |> MapSet.new()
  end

  @doc """
  Records the copy. `{:ok, copy}`, or `{:error, :copied}` when it was copied already, so
  a job run twice keeps one file.
  """
  def record(team_id, d4h_document_id) do
    changeset =
      %D4HFileCopy{team_id: team_id, d4h_document_id: d4h_document_id}
      |> change()
      |> unique_constraint([:team_id, :d4h_document_id])

    case Repo.insert(changeset) do
      {:ok, copy} -> {:ok, copy}
      {:error, _changeset} -> {:error, :copied}
    end
  end

  @doc """
  Forgets the copy, so the next full refresh copies it again: for a file the virus
  check never answered for (#1184 R51).
  """
  def forget(team_id, d4h_document_id) do
    D4HFileCopy
    |> where([c], c.team_id == ^team_id and c.d4h_document_id == ^d4h_document_id)
    |> Repo.delete_all()

    :ok
  end
end
