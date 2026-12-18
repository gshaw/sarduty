defmodule App.Operation.CheckFile do
  @moduledoc """
  Reads the virus check's answer for a new file (#1184 Part 2) and acts on it. The
  bucket's GuardDuty Malware Protection tags each stored object it scans
  (FileStore.virus_check/1); a file is every variant it keeps, so a photo is three.

  Clean once every variant is `NO_THREATS_FOUND`: the file shows to the team. A virus in
  any one deletes the file and emails whoever added it. A variant the check can't read
  (`UNSUPPORTED`, such as a file with a password) does the same with another email. A
  broken check (`ACCESS_DENIED`, `FAILED`), or no answer an hour after the check began,
  refuses the file as one it couldn't read, and goes to Honeybadger, since the bucket's
  setup is ours to fix.

  A copy from D4H emails nobody. One the check refused stays recorded, so it's never
  copied again; one a broken check refused is forgotten, so the next full refresh
  copies it again (R51).

  `verdict/2` is the rule, pure; `call/3` reads the tags and acts. A batch's photo
  (#1224) has the same check through `look/4`, and App.Operation.CheckBatchPhoto acts.
  """

  import Ecto.Query

  alias App.Adapter.FileStore
  alias App.Model.D4HFileCopy
  alias App.Model.RecordFile
  alias App.Repo
  alias App.Worker.CheckFileWorker
  alias App.Worker.EmailFileRefusedWorker

  require Logger

  @hour 3600

  @doc """
  Pure. What the answers say, one per stored variant, each a GuardDuty status or nil
  before it answers, `waited` seconds after the check began: `:clean`, `:virus`,
  `:unreadable`, `:broken`, `:no_answer` past the hour, or `:waiting`.
  """
  def verdict(answers, waited) when is_list(answers) and is_integer(waited) do
    cond do
      "THREATS_FOUND" in answers -> :virus
      "UNSUPPORTED" in answers -> :unreadable
      Enum.any?(answers, &(&1 in ["ACCESS_DENIED", "FAILED"])) -> :broken
      answers != [] and Enum.all?(answers, &(&1 == "NO_THREATS_FOUND")) -> :clean
      waited >= @hour -> :no_answer
      true -> :waiting
    end
  end

  @doc """
  Checks the file with id `file_id`, whose check began at `since`. `:ok` once it's
  settled, or gone, or `{:waiting, seconds}` until the next look.
  """
  def call(file_id, %DateTime{} = since, %DateTime{} = now) do
    case Repo.get(RecordFile, file_id) do
      %RecordFile{checking: true} = file ->
        keys = file |> RecordFile.keys() |> Enum.map(&elem(&1, 1))
        metadata = %{file_id: file.id, team_id: file.team_id}

        with verdict when is_atom(verdict) <- look(keys, since, now, metadata),
             do: act(file, verdict)

      _gone_or_clean ->
        :ok
    end
  end

  @doc """
  Reads the answers for the stored `keys`: a `verdict/2`, or `{:waiting, seconds}` until
  the next look. A broken check or no answer goes to Honeybadger with `metadata`.
  """
  def look(keys, since, now, metadata) do
    waited = DateTime.diff(now, since)

    case keys |> Enum.map(&answer/1) |> verdict(waited) do
      :waiting ->
        {:waiting, next_look(waited)}

      verdict when verdict in [:broken, :no_answer] ->
        Honeybadger.notify(
          %RuntimeError{message: "The virus check gave no answer: #{verdict}"},
          metadata: metadata,
          fingerprint: "file-virus-check"
        )

        verdict

      verdict ->
        verdict
    end
  end

  # A store that didn't answer is a check that hasn't: the hour covers both.
  defp answer(key) do
    case FileStore.virus_check(key) do
      {:ok, status} ->
        status

      {:error, reason} ->
        Logger.warning("A file's virus check did not read: #{inspect(reason)}")
        nil
    end
  end

  defp act(file, :clean) do
    {count, _} =
      RecordFile
      |> where([f], f.id == ^file.id and f.checking)
      |> Repo.update_all(set: [checking: false])

    if count > 0, do: RecordFile.changed(file)
    :ok
  end

  defp act(file, verdict) when verdict in [:broken, :no_answer],
    do: refuse(file, :unreadable, again?: true)

  defp act(file, verdict), do: refuse(file, verdict, again?: false)

  # Most files are scanned in seconds; a large one takes minutes.
  defp next_look(waited) when waited < 60, do: 5
  defp next_look(waited) when waited < 600, do: 30
  defp next_look(_waited), do: 120

  defp refuse(file, reason, again?: again?) do
    {:ok, _} =
      Repo.transaction(fn ->
        {count, _} =
          RecordFile |> where([f], f.id == ^file.id and f.checking) |> Repo.delete_all()

        if count > 0 do
          file |> RecordFile.keys() |> Enum.map(&elem(&1, 1)) |> FileStore.delete_later()
          tell(file, reason, again?)
        end
      end)

    RecordFile.changed(file)
    :ok
  end

  defp tell(%RecordFile{d4h_document_id: nil, added_by_user_id: user_id} = file, reason, _again?)
       when is_integer(user_id),
       do: EmailFileRefusedWorker.enqueue(file, reason)

  defp tell(%RecordFile{d4h_document_id: id} = file, _reason, true) when is_integer(id),
    do: D4HFileCopy.forget(file.team_id, id)

  defp tell(_file, _reason, _again?), do: :ok

  @doc "Queues the check of a file just inserted checking, in the insert's transaction."
  def start(%RecordFile{checking: true} = file, now), do: CheckFileWorker.enqueue(file, now)
  def start(%RecordFile{}, _now), do: :ok
end
