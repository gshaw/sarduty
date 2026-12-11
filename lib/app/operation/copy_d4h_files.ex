defmodule App.Operation.CopyD4HFiles do
  @moduledoc """
  Copies the files D4H holds on a team's activities, equipment items, and equipment
  models into Files, on the same record here (#1184 Part 4). It runs after each full
  refresh, as App.Worker.CopyD4HFilesWorker, on a D4H team with Files on.

  It only adds. A D4H file is copied once: App.Model.D4HFileCopy keeps its id after the
  file here is deleted or changed, so nothing comes back. Nothing is written to D4H.

  A copy is kept as Add files keeps a file (Service.RecordFile.prepare/3), with D4H's
  title as its name, when D4H got it as Added, and the member D4H names as who added it.
  Restricted in D4H, or not said to be unrestricted, is Team admins only. Only photos
  and PDFs come for now: any other type is left uncopied, so the copy takes it once SAR
  Duty keeps every type. A file SAR Duty can't read is recorded and never tried again,
  and one that didn't download is tried again at the next full refresh. A file over
  100 MB stays in D4H.

  `plan/3` and `row/3` are the rules, pure; `call/1` fetches, keeps, and records.
  """

  import Ecto.Query

  alias App.Adapter.D4H
  alias App.Model.Activity
  alias App.Model.D4HFileCopy
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
  alias App.Model.Member
  alias App.Model.RecordFile
  alias App.Model.Team
  alias App.Repo

  require Logger

  # Add files' 25 MB guards a browser upload. This guards the server's 1 GB of memory
  # (fly.toml), and still takes a large manual (#1184 AS28).
  @max_bytes 100_000_000

  # The photo types Add files reads (Service.Image.kind/1), by D4H's MIME type or extension.
  # cspell:ignore webp heif
  @photo_types ~w(image/jpeg image/png image/gif image/webp image/heic image/heif)
  @photo_extensions ~w(jpg jpeg png gif webp heic heif)

  @activity_kinds %{event: "event", exercise: "exercise", incident: "incident"}

  @doc "The largest file copied."
  def max_bytes, do: @max_bytes

  @doc "Whether the team copies from D4H: Files on, and D4H rather than SAR Duty Records."
  def copies?(%Team{} = team), do: RecordFile.on?(team) and not D4H.records?(team)

  @doc """
  Copies what D4H has that the team hasn't copied. `{:ok, counts}` with how many were
  `copied`, `unread`, `left` for a type SAR Duty doesn't keep yet, and `failed` to
  download, or `{:ok, :off}` for a team that doesn't copy, or is gone.
  """
  def call(team_id) do
    team = Repo.get(Team, team_id)

    if team && copies?(team) do
      d4h = D4H.build_context_from_team(team)
      documents = D4H.fetch_record_documents(d4h)
      records = records(team, documents)
      members = members(team, documents)

      results =
        documents
        |> plan(records, D4HFileCopy.copied_ids(team.id))
        |> Enum.map(fn {document, record} -> copy(d4h, document, record, members) end)

      counts = Map.merge(%{copied: 0, unread: 0, left: 0, failed: 0}, Enum.frequencies(results))
      Logger.info("Copied files for team #{team.id}: #{inspect(counts)}")
      {:ok, counts}
    else
      {:ok, :off}
    end
  end

  @doc """
  Pure. The documents to copy now, each with its record here, in D4H's order. `records`
  maps `{target_kind, d4h_id}` to the team's Activity (with logged minutes),
  EquipmentItem, or EquipmentModel. Left out: one copied before (`copied`, a MapSet of
  D4H ids), one on a record the team doesn't have or that takes no files, one over
  100 MB, and one that isn't a photo or a PDF.
  """
  def plan(documents, records, copied) do
    for document <- documents,
        not MapSet.member?(copied, document.d4h_document_id),
        record = Map.get(records, {document.target_kind, document.d4h_target_id}),
        record != nil and takes_files?(record),
        small_enough?(document),
        kept_type?(document),
        do: {document, record}
  end

  defp takes_files?(%Activity{} = activity),
    do: Activity.takes_files?(activity) and activity.deleted_at == nil

  defp takes_files?(_item_or_model), do: true

  defp small_enough?(%D4H.Document{file_size: size}),
    do: not is_integer(size) or size <= @max_bytes

  defp kept_type?(%D4H.Document{file_type: type, file_extension: ext}) do
    type = String.downcase(type || "")
    ext = String.downcase(ext || "")
    type == "application/pdf" or ext == "pdf" or type in @photo_types or ext in @photo_extensions
  end

  @doc """
  Pure. The row a copy makes, before Service.RecordFile.prepare/3 fills in the file:
  on `record`, added when D4H got it, by the member D4H names when `members` (D4H member
  id to local id) has them, and Team admins only unless D4H says it's unrestricted.
  """
  def row(%D4H.Document{} = document, record, members) do
    %{
      on_record(record)
      | team_id: record.team_id,
        member_id: Map.get(members, document.d4h_created_by_member_id),
        admins_only: document.restricted?,
        d4h_document_id: document.d4h_document_id,
        inserted_at: usec(document.created_at),
        updated_at: usec(document.created_at)
    }
  end

  # D4H sends milliseconds; the row keeps microseconds. nil lets the insert set now.
  defp usec(nil), do: nil
  defp usec(%DateTime{microsecond: {us, _precision}} = at), do: %{at | microsecond: {us, 6}}

  defp on_record(%Activity{id: id}), do: %RecordFile{activity_id: id}
  defp on_record(%EquipmentItem{id: id}), do: %RecordFile{equipment_item_id: id}
  defp on_record(%EquipmentModel{id: id}), do: %RecordFile{equipment_model_id: id}

  @doc ~s(Pure. A copy's name: D4H's title, with its extension when the title lacks it, "Manual" + ".pdf".)
  def name(%D4H.Document{title: title, file_extension: ext}) do
    title = String.trim(title || "")
    ext = String.trim(ext || "")
    title = if title == "", do: "File", else: title

    cond do
      ext == "" -> title
      title |> Path.extname() |> String.downcase() == "." <> String.downcase(ext) -> title
      true -> "#{title}.#{ext}"
    end
  end

  defp copy(d4h, document, record, members) do
    case D4H.fetch_document(d4h, document.d4h_document_id) do
      {:ok, bytes, _content_type} ->
        keep(document, record, members, bytes)

      {:error, response} ->
        Logger.warning(
          "Document #{document.d4h_document_id} didn't download: #{inspect(response.status)}"
        )

        :failed
    end
  end

  defp keep(document, record, members, bytes) do
    # Left for later, not recorded: a type SAR Duty doesn't keep yet, and a file larger
    # than D4H listed it.
    if Service.MemberFile.type(bytes) == :unknown or byte_size(bytes) > @max_bytes do
      :left
    else
      case Service.RecordFile.prepare(bytes, name(document), @max_bytes) do
        {:ok, prepared} ->
          document |> row(record, members) |> RecordFile.prepared(prepared) |> save(prepared)

        {:error, _text} ->
          D4HFileCopy.record(record.team_id, document.d4h_document_id)
          :unread
      end
    end
  end

  # The copy's record and the file's row go in together, so a job run twice keeps one.
  defp save(file, prepared) do
    with :ok <- RecordFile.put_variants(file, prepared.files),
         {:ok, _file} <- insert(file) do
      :copied
    else
      error ->
        RecordFile.delete_variants_later(file)
        if error == {:error, :copied}, do: :copied, else: failed(error)
    end
  end

  defp insert(file) do
    Repo.transaction(fn ->
      with {:ok, _copy} <- D4HFileCopy.record(file.team_id, file.d4h_document_id),
           {:ok, file} <- Repo.insert(file) do
        file
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp failed(error) do
    Logger.error("A copied file did not save: #{inspect(error)}")
    :failed
  end

  defp records(team, documents) do
    activities =
      Activity
      |> where([a], a.team_id == ^team.id)
      |> where([a], a.d4h_activity_id in ^target_ids(documents, Map.keys(@activity_kinds)))
      |> Repo.all()
      |> Activity.put_logged_minutes(team.id)
      |> Map.new(&{{activity_kind(&1), &1.d4h_activity_id}, &1})

    items =
      EquipmentItem
      |> where([i], i.team_id == ^team.id)
      |> where([i], i.d4h_equipment_id in ^target_ids(documents, [:equipment_item]))
      |> Repo.all()
      |> Map.new(&{{:equipment_item, &1.d4h_equipment_id}, &1})

    models =
      EquipmentModel
      |> where([m], m.team_id == ^team.id)
      |> where([m], m.d4h_model_id in ^target_ids(documents, [:equipment_model]))
      |> Repo.all()
      |> Map.new(&{{:equipment_model, &1.d4h_model_id}, &1})

    activities |> Map.merge(items) |> Map.merge(models)
  end

  defp target_ids(documents, kinds),
    do: for(d <- documents, d.target_kind in kinds, uniq: true, do: d.d4h_target_id)

  defp activity_kind(%Activity{activity_kind: name}),
    do:
      Enum.find_value(@activity_kinds, fn
        {kind, ^name} -> kind
        _other -> nil
      end)

  defp members(team, documents) do
    ids =
      for d <- documents, d.d4h_created_by_member_id, uniq: true, do: d.d4h_created_by_member_id

    Member
    |> where([m], m.team_id == ^team.id and m.d4h_member_id in ^ids)
    |> select([m], {m.d4h_member_id, m.id})
    |> Repo.all()
    |> Map.new()
  end
end
