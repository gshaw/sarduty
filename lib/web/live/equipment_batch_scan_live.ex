defmodule Web.EquipmentBatchScanLive do
  use Web,
      {:live_view_narrow_layout,
       access: :team,
       view_events: ~w(scanned typed type scan_failed rescan),
       member_events: ["flag"]}

  import Web.Components.EquipmentBatch

  alias App.ViewData.EquipmentBatchScan
  alias App.ViewData.EquipmentBatchTree
  alias Web.BatchPages

  # Scanning a label in one place of an equipment batch (#1224): an item directly in it
  # opens, a free code starts a new item there, and a code something else has stops.
  def mount(%{"batch_id" => batch_id} = params, _session, socket) do
    socket = BatchPages.open(socket, batch_id, :crew, &changed/2)

    case BatchPages.place(socket.assigns.tree, params["in"]) do
      nil ->
        {:ok, BatchPages.to_start(socket)}

      place ->
        {:ok,
         assign(socket,
           page_title: "Scan in #{EquipmentBatchTree.title(socket.assigns.tree, place)}",
           place: place,
           typing?: false,
           scan_failed: false,
           error: nil,
           conflict: nil
         )}
    end
  end

  defp changed(socket, batch) do
    socket = BatchPages.put(socket, batch)

    if EquipmentBatchTree.place?(socket.assigns.tree, socket.assigns.place),
      do: socket,
      else: BatchPages.to_start(socket)
  end

  def handle_event(event, %{"code" => code}, socket) when event in ["scanned", "typed"] do
    %{tree: tree, place: place} = socket.assigns
    {:noreply, read(socket, EquipmentBatchScan.read(tree, place, code))}
  end

  def handle_event("type", _params, socket),
    do:
      {:noreply, assign(socket, typing?: !socket.assigns.typing?, scan_failed: false, error: nil)}

  def handle_event("scan_failed", _params, socket),
    do: {:noreply, assign(socket, scan_failed: true)}

  def handle_event("rescan", _params, socket),
    do: {:noreply, assign(socket, conflict: nil, error: nil)}

  def handle_event("flag", _params, %{assigns: %{conflict: %{code: code}}} = socket),
    do: {:noreply, BatchPages.flag(socket, code)}

  defp read(%{assigns: %{current_team: team, tree: tree}} = socket, {:open, found}),
    do: push_navigate(socket, to: BatchPages.place_path(team, tree, found))

  defp read(%{assigns: %{current_team: team, tree: tree, place: place}} = socket, {:add, code}),
    do: push_navigate(socket, to: BatchPages.add_path(team, tree, place, code: code))

  defp read(socket, :unreadable), do: socket |> assign(error: unreadable_text()) |> error_sound()

  defp read(socket, {:conflict, conflict}),
    do: socket |> assign(conflict: conflict, error: nil) |> error_sound()

  defp error_sound(socket), do: push_event(socket, "scan-sound", %{sound: :error})

  def render(assigns) do
    ~H"""
    <.batch_path team={@current_team} tree={@tree} place={@place} to />
    <.code_conflict
      :if={@conflict}
      team={@current_team}
      tree={@tree}
      place={@place}
      conflict={@conflict}
      cancel={BatchPages.place_path(@current_team, @tree, @place)}
    />
    <div :if={!@conflict}>
      <h1 class="title">{@page_title}</h1>
      <p class="lead">Scan a label in here to open its item, or a new label to add one.</p>
      <p :if={@error} id="scan-error" role="alert" class="text-danger-text mb-2">
        {@error} Scan it again, or type the code.
      </p>
      <.code_reader
        label="Scan a label"
        typing?={@typing?}
        scan_failed={@scan_failed}
        code_label="Barcode"
      >
        <:actions>
          <.button
            id="scan-cancel"
            navigate={BatchPages.place_path(@current_team, @tree, @place)}
          >
            Cancel
          </.button>
        </:actions>
      </.code_reader>
    </div>
    """
  end
end
