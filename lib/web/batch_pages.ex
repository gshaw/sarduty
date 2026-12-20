defmodule Web.BatchPages do
  @moduledoc """
  What every page of an equipment batch shares (#1224). `open/4` finds the batch for the
  person, or 404s, and keeps it right from then on: it checks they can still open it
  before each event, reads it again when anyone changes it, and sends them away once they
  can't. The write is checked again inside its own transaction
  (App.Operation.ChangeEquipmentBatch). The rest are the pages' addresses.

  A place in an address is `in=draft-3` or `in=item-12`, the batch's draft or the team's
  item by its id here, and nothing for the batch's start.
  """

  use Phoenix.VerifiedRoutes,
    endpoint: Web.Endpoint,
    router: Web.Router,
    statics: Web.static_paths()

  import Phoenix.Component, only: [assign: 2, upload_errors: 2]
  import Phoenix.LiveView
  import Web.Components.Core, only: [upload_error: 3]

  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchPosition
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.FlagEquipmentItem
  alias App.Operation.RunEquipmentBatch
  alias App.Operation.SaveEquipmentBatchPhoto
  alias App.ViewData.EquipmentBatchTree

  @doc """
  Assigns `who`, `batch`, `tree`, and `can_change?`, for `:crew` or `:admin` pages.
  `changed` runs on the socket when someone changes the batch, with the batch as it is
  now: by default it's read again (`put/2`), and a page with work in hand keeps its own.
  """
  def open(socket, batch_id, role, changed \\ &put/2) do
    team = socket.assigns.current_team
    who = Map.take(socket.assigns, [:team_admin?, :viewing_as])

    who =
      Map.merge(who, %{user: socket.assigns.current_user, member: socket.assigns.current_member})

    batch = EquipmentBatch.open(team, who, batch_id, role) || raise(Web.Status.NotFound)
    if connected?(socket), do: Phoenix.PubSub.subscribe(App.PubSub, EquipmentBatch.topic(batch))

    socket
    |> assign(who: who)
    |> put(RunEquipmentBatch.settle(batch))
    |> attach_hook(:batch_events, :handle_event, &before_event(&1, &2, &3, role))
    |> attach_hook(:batch_changes, :handle_info, &on_change(&1, &2, role, changed))
  end

  defp reopen(socket, role) do
    %{current_team: team, who: who, batch: batch} = socket.assigns
    EquipmentBatch.open(team, who, batch.id, role)
  end

  defp before_event(_event, _params, socket, role) do
    if reopen(socket, role), do: {:cont, socket}, else: {:halt, leave(socket)}
  end

  defp on_change({:batch_changed, _id}, socket, role, changed) do
    case reopen(socket, role) do
      nil -> {:halt, leave(socket)}
      batch -> {:halt, changed.(socket, batch)}
    end
  end

  defp on_change(_message, socket, _role, _changed), do: {:cont, socket}

  defp leave(socket) do
    socket
    |> put_flash(:error, ChangeEquipmentBatch.error_text(:gone))
    |> push_navigate(to: ~p"/teams/#{socket.assigns.current_team}")
  end

  @doc "The batch as `batch` has it, with its drafts read now."
  def put(socket, %EquipmentBatch{} = batch) do
    %{current_team: team, team_admin?: team_admin?} = socket.assigns

    assign(socket,
      batch: batch,
      tree: EquipmentBatchTree.load(team, batch),
      can_change?: batch.status == :draft or (batch.status == :needs_attention and team_admin?)
    )
  end

  @doc "The batch and its drafts, read now."
  def reload(socket), do: put(socket, App.Repo.reload!(socket.assigns.batch))

  @doc "The place `in=` names, or nil when the batch doesn't have it now."
  def place(tree, "draft-" <> id), do: known(tree, {:draft, integer(id)})
  def place(tree, "item-" <> id), do: item_place(tree, integer(id))
  def place(_tree, nil), do: :start
  def place(_tree, _other), do: nil

  defp item_place(tree, id) do
    with %{} = item <- Enum.find(tree.within, &(&1.id == id)),
         do: known(tree, {:item, item.d4h_equipment_id})
  end

  defp known(tree, place), do: if(EquipmentBatchTree.place?(tree, place), do: place)

  defp integer(id) do
    case Integer.parse(id) do
      {id, ""} -> id
      _other -> nil
    end
  end

  @doc "Sends someone whose place left the batch to its start."
  def to_start(socket) do
    %{current_team: team, batch: batch} = socket.assigns

    socket
    |> put_flash(:error, ChangeEquipmentBatch.error_text(:deleted))
    |> push_navigate(to: start_path(team, batch))
  end

  def start_path(team, batch), do: ~p"/teams/#{team}/equipment/batches/#{batch.id}"

  @doc "The batch where the person last worked, or its start."
  def resume_path(team, batch),
    do: ~p"/teams/#{team}/equipment/batches/#{batch.id}?#{[resume: true]}"

  @doc "Where Equipment's list of batches sends a team admin."
  def list_path(team, %{status: :draft} = batch), do: resume_path(team, batch)
  def list_path(team, batch), do: results_path(team, batch)

  def review_path(team, batch), do: ~p"/teams/#{team}/equipment/batches/#{batch.id}/review"
  def results_path(team, batch), do: ~p"/teams/#{team}/equipment/batches/#{batch.id}/results"

  def categories_path(team, batch),
    do: ~p"/teams/#{team}/equipment/batches/#{batch.id}/categories"

  @doc "The page that shows what's in `place`."
  def place_path(team, tree, place, params \\ [])

  def place_path(team, %{batch: batch}, :start, params),
    do: ~p"/teams/#{team}/equipment/batches/#{batch.id}?#{params}"

  def place_path(team, %{batch: batch}, {:draft, id}, params),
    do: ~p"/teams/#{team}/equipment/batches/#{batch.id}/items/#{id}?#{params}"

  def place_path(team, %{batch: batch} = tree, {:item, d4h_id}, params),
    do:
      ~p"/teams/#{team}/equipment/batches/#{batch.id}/existing/#{tree.copy[d4h_id].id}?#{params}"

  @doc "The form that adds an item in `place`."
  def add_path(team, tree, place, params \\ []),
    do:
      ~p"/teams/#{team}/equipment/batches/#{tree.batch.id}/items/new?#{place_params(tree, place) ++ params}"

  def edit_path(team, tree, draft_id, params \\ []),
    do: ~p"/teams/#{team}/equipment/batches/#{tree.batch.id}/items/#{draft_id}/edit?#{params}"

  def scan_path(team, tree, place),
    do: ~p"/teams/#{team}/equipment/batches/#{tree.batch.id}/scan?#{place_params(tree, place)}"

  @doc "The page that scans a row of items like draft `like` into `place`."
  def run_path(team, tree, place, like),
    do:
      ~p"/teams/#{team}/equipment/batches/#{tree.batch.id}/scan-more?#{[{:like, like} | place_params(tree, place)]}"

  def photo_path(team, photo, size \\ :tile),
    do:
      ~p"/teams/#{team}/equipment/batches/#{photo.equipment_batch_id}/photos/#{photo.id}?#{[size: size]}"

  defp place_params(_tree, :start), do: []
  defp place_params(_tree, {:draft, id}), do: [in: "draft-#{id}"]
  defp place_params(tree, {:item, d4h_id}), do: [in: "item-#{tree.copy[d4h_id].id}"]

  @doc "Where the person last worked in the batch, or its start when that's gone."
  def last_place(%{assigns: %{tree: tree, batch: batch, current_user: user}}) do
    place = EquipmentBatchPosition.get(batch, user)
    if EquipmentBatchTree.place?(tree, place), do: place, else: :start
  end

  @doc "Puts an error a change returned in a toast, with the batch read again."
  def refused(socket, reason) do
    socket |> reload() |> put_flash(:error, ChangeEquipmentBatch.error_text(reason))
  end

  @doc "Flags where the item with barcode `code` was found, and goes back to the place."
  def flag(socket, code) do
    %{current_team: team, who: who, batch: batch, tree: tree, place: place} = socket.assigns

    case FlagEquipmentItem.call(team, who, batch.id, place, code, DateTime.utc_now()) do
      {:ok, flag} ->
        socket
        |> put_flash(:info, "Flagged #{flag.title} for a team admin.")
        |> push_navigate(to: place_path(team, tree, place))

      {:error, reason} ->
        socket |> assign(conflict: nil) |> refused(reason)
    end
  end

  @doc """
  Drops the photos `names`' uploads can't take, with why in `photo_error`, and leaves the
  ones they can.
  """
  def drop_bad_photos(socket, names) do
    bad =
      for name <- names,
          upload = socket.assigns.uploads[name],
          entry <- upload.entries,
          error <- upload |> upload_errors(entry) |> Enum.take(1),
          do: {name, entry.ref, upload_error(error, upload, "a photo")}

    Enum.reduce(bad, socket, fn {name, ref, text}, socket ->
      socket |> cancel_upload(name, ref) |> assign(photo_error: text)
    end)
  end

  @doc "An uploaded photo as it's kept (SaveEquipmentBatchPhoto.prepare/2)."
  def take_photo(socket, entry) do
    consume_uploaded_entry(socket, entry, fn %{path: path} ->
      {:ok, path |> File.read!() |> SaveEquipmentBatchPhoto.prepare(entry.client_name)}
    end)
  end
end
