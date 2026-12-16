defmodule Web.EquipmentBatchLive do
  use Web,
      {:live_view_narrow_layout,
       access: :team, view_events: ["moving"], member_events: ~w(pack reopen move)}

  import Web.Components.EquipmentBatch

  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentBatchPosition
  alias App.Model.Member
  alias App.Operation.ChangeEquipmentBatch
  alias App.ViewData.EquipmentBatchTree
  alias Web.BatchPages
  alias Web.EquipmentBatchPresence

  # Inside one place of an equipment batch (#1224): where it starts, a draft, or an item
  # the team has in there. What's directly in it, who is working where, and the way to add
  # the next item. The batch's crew and team admins open it, and come back to the last
  # place they had open.
  def mount(%{"batch_id" => batch_id} = params, _session, socket) do
    socket = BatchPages.open(socket, batch_id, :crew, &changed/2)

    cond do
      params["resume"] ->
        %{current_team: team, tree: tree} = socket.assigns
        place = BatchPages.last_place(socket)
        {:ok, push_navigate(socket, to: BatchPages.place_path(team, tree, place))}

      place = place(socket.assigns, params["id"]) ->
        {:ok, socket |> assign(place: place, moving?: false, back: params["back"]) |> enter()}

      true ->
        {:ok, BatchPages.to_start(socket)}
    end
  end

  def handle_params(params, _uri, socket),
    do: {:noreply, assign(socket, moving?: params["move"] == "true")}

  defp place(%{live_action: :start}, _id), do: :start

  # One whose place is gone opens too, since that's where it's moved from.
  defp place(%{live_action: :draft, tree: tree}, id) do
    with nil <- BatchPages.place(tree, "draft-#{id}") do
      Enum.find_value(tree.drafts, &if("#{&1.id}" == id, do: {:draft, &1.id}))
    end
  end

  defp place(%{live_action: :existing, tree: tree}, id), do: BatchPages.place(tree, "item-#{id}")

  # Only a connected page counts as someone there, and View as leaves no trace.
  defp enter(%{assigns: %{viewing_as: nil}} = socket) do
    if connected?(socket), do: enter_here(socket.assigns)
    load(socket)
  end

  defp enter(socket), do: load(socket)

  defp enter_here(%{batch: batch, current_user: user, place: place} = assigns) do
    EquipmentBatchPosition.put!(batch, user, place)
    EquipmentBatchPresence.enter(batch, user, name(assigns), place)
  end

  defp name(%{current_member: %Member{name: name}}), do: name

  defp name(%{current_team: team, current_user: user}),
    do: Member.name_for_user(team, user, DateTime.utc_now())

  defp changed(socket, batch) do
    socket = BatchPages.put(socket, batch)

    if here?(socket.assigns.tree, socket.assigns.place),
      do: load(socket),
      else: BatchPages.to_start(socket)
  end

  defp here?(tree, {:draft, id}), do: EquipmentBatchTree.draft(tree, id) != nil
  defp here?(tree, place), do: EquipmentBatchTree.place?(tree, place)

  defp load(%{assigns: %{tree: tree, place: place}} = socket) do
    draft = draft(tree, place)

    socket
    |> assign(
      page_title: EquipmentBatchTree.title(tree, place),
      draft: draft,
      item: item(tree, place),
      takes: EquipmentBatchTree.takes(tree, place),
      drafts: EquipmentBatchTree.children(tree, place),
      existing: EquipmentBatchTree.existing(tree, place),
      parent: parent(tree, place),
      changes?: changes?(draft, socket.assigns)
    )
    |> assign_working()
  end

  defp changes?(nil, _assigns), do: false
  defp changes?(draft, assigns), do: EquipmentBatchItem.open?(draft) and assigns.can_change?

  defp parent(tree, place),
    do: if(EquipmentBatchTree.place?(tree, place), do: EquipmentBatchTree.parent(tree, place))

  defp draft(tree, {:draft, id}), do: EquipmentBatchTree.draft(tree, id)
  defp draft(_tree, _place), do: nil

  defp item(tree, :start), do: tree.start_item
  defp item(tree, {:item, d4h_id}), do: tree.copy[d4h_id]
  defp item(_tree, _draft), do: nil

  defp assign_working(socket) do
    %{batch: batch, tree: tree, current_user: user, place: place} = socket.assigns
    assign(socket, working: EquipmentBatchPresence.working(batch, tree, user, place))
  end

  def handle_info(%Phoenix.Socket.Broadcast{event: "presence_diff"}, socket),
    do: {:noreply, assign_working(socket)}

  def handle_event("moving", %{"move" => move}, socket),
    do:
      {:noreply,
       push_patch(socket,
         to: here(socket.assigns, if(move == "true", do: [move: true], else: []))
       )}

  def handle_event("pack", _params, socket), do: {:noreply, pack(socket, true)}
  def handle_event("reopen", _params, socket), do: {:noreply, pack(socket, false)}

  def handle_event("move", %{"to" => to}, %{assigns: %{draft: %{id: id}}} = socket) do
    case BatchPages.place(socket.assigns.tree, to_place(to)) do
      nil ->
        {:noreply, BatchPages.refused(socket, "Choose where it goes.")}

      place ->
        {:noreply,
         change(socket, &ChangeEquipmentBatch.move(&1, &2, &3, id, place, &4), &moved/1)}
    end
  end

  # "" is what the list sends with nothing chosen, and the start's own value is "start".
  defp to_place("start"), do: nil
  defp to_place(to), do: to

  defp moved(%{assigns: %{back: "review", current_team: team, batch: batch}} = socket),
    do: push_navigate(socket, to: BatchPages.review_path(team, batch))

  defp moved(socket) do
    socket = BatchPages.reload(socket)
    %{tree: tree, place: place} = socket.assigns
    parent = EquipmentBatchTree.parent(tree, place)

    socket
    |> put_flash(:info, "Moved to #{EquipmentBatchTree.title(tree, parent)}.")
    |> push_patch(to: here(socket.assigns, []))
    |> load()
  end

  defp pack(%{assigns: %{draft: %{id: id}}} = socket, packed?),
    do:
      change(
        socket,
        &ChangeEquipmentBatch.pack(&1, &2, &3, id, packed?, &4),
        &packed(&1, packed?)
      )

  defp pack(socket, _packed?), do: socket

  defp packed(%{assigns: %{current_team: team, tree: tree, parent: parent}} = socket, true),
    do: push_navigate(socket, to: BatchPages.place_path(team, tree, parent || :start))

  defp packed(socket, false), do: socket |> BatchPages.reload() |> load()

  defp change(socket, fun, done) do
    %{current_team: team, who: who, batch: batch} = socket.assigns

    case fun.(team, who, batch.id, DateTime.utc_now()) do
      {:ok, _result} -> done.(socket)
      {:error, reason} -> socket |> BatchPages.refused(reason) |> load()
    end
  end

  defp here(%{current_team: team, tree: tree, place: place, back: back}, params),
    do:
      BatchPages.place_path(
        team,
        tree,
        place,
        if(back, do: [{:back, back} | params], else: params)
      )

  defp move_options(tree, draft) do
    for {path, place} <- EquipmentBatchTree.move_places(tree, draft),
        do: {path, value(tree, place)}
  end

  defp value(_tree, :start), do: "start"
  defp value(_tree, {:draft, id}), do: "draft-#{id}"
  defp value(tree, {:item, d4h_id}), do: "item-#{tree.copy[d4h_id].id}"

  def render(assigns) do
    ~H"""
    <.batch_path team={@current_team} tree={@tree} place={@place} />
    <h1 class="title">{@page_title}</h1>
    <p id="batch-name" class="hint mb-3">Batch: {@batch.name}</p>

    <.closed_note
      :if={!@can_change?}
      batch={@batch}
      team={@current_team}
      team_admin?={@team_admin?}
    />

    <section :if={@draft} id="batch-item" class="flex flex-wrap items-start gap-3 mb-6">
      <.batch_photo
        :for={photo <- Enum.reject(@draft.photos, &(&1.outcome == :added))}
        team={@current_team}
        photo={photo}
        of={@draft.title}
        size={:lg}
        link
      />
      <div class="min-w-0">
        <p :if={@draft.barcode} class="mono mb-0">{@draft.barcode}</p>
        <p :if={@draft.quantity > 1} class="mb-0">Quantity {@draft.quantity}</p>
        <p :if={@draft.serial} class="hint mb-0">Serial number {@draft.serial}</p>
        <p :if={Enum.any?(@draft.photos, &(&1.state == :refused))} class="text-danger-text mb-0">
          A photo did not pass the virus check. Take it again.
        </p>
        <p id="batch-item-state" class="hint mb-0">{state(@draft, @service)}</p>
        <.a
          :if={@changes?}
          id="batch-change"
          navigate={BatchPages.edit_path(@current_team, @tree, @draft.id)}
        >Change details</.a>
      </div>
    </section>

    <section :if={@item} id="batch-existing" class="mb-6">
      <p :if={@item.barcode} class="mono">{@item.barcode}</p>
      <p class="hint">Already in {@service}.</p>
      <.a navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}"}>View item</.a>
    </section>

    <%= if @can_change? do %>
      <.page_actions :if={@takes == :ok} id="batch-actions" primary={!@moving?}>
        <:action id="batch-add" navigate={BatchPages.add_path(@current_team, @tree, @place)}>
          Add item
        </:action>
        <:action id="batch-scan" navigate={BatchPages.scan_path(@current_team, @tree, @place)}>
          Scan a label
        </:action>
        <:note>Add a compartment, a case, or a loose item.</:note>
      </.page_actions>
      <p :if={@takes != :ok} id="batch-takes-none" class="hint mb-6">{elem(@takes, 1)}</p>
    <% end %>

    <section id="batch-inside" class="mb-6">
      <h2 class="heading">Inside {@page_title}</h2>
      <p :if={@drafts == [] and @existing == []} id="batch-empty">No items inside yet.</p>
      <.row_count
        count={length(@drafts) + length(@existing)}
        noun="items"
        id="batch-inside-count"
      />
      <ul id="batch-inside-list">
        <.inside_row
          :for={item <- @existing}
          id={"existing-#{item.id}"}
          title={item.title}
          code={item.barcode}
          names={@working[{:item, item.d4h_equipment_id}]}
          path={BatchPages.place_path(@current_team, @tree, {:item, item.d4h_equipment_id})}
        />
        <.inside_row
          :for={draft <- @drafts}
          id={"draft-#{draft.id}"}
          title={EquipmentBatchTree.counted_title(draft)}
          code={draft.barcode}
          packed?={draft.packed}
          names={@working[{:draft, draft.id}]}
          path={BatchPages.place_path(@current_team, @tree, {:draft, draft.id})}
        >
          <.batch_photo team={@current_team} photo={picture(draft)} of={draft.title} />
        </.inside_row>
      </ul>
      <div :if={@can_change? and @takes == :ok} class="mt-3">
        <p :if={compartments?(assigns)}>
          <.a id="batch-add-compartment" navigate={BatchPages.add_path(@current_team, @tree, @place)}>Add another compartment</.a>
        </p>
        <p :if={last = List.last(@drafts)}>
          <.a
            id="batch-add-like"
            navigate={BatchPages.add_path(@current_team, @tree, @place, like: last.id)}
          >Add another like {last.title}</.a>
        </p>
      </div>
    </section>

    <section :if={@changes?} id="batch-finish" class="mb-6">
      <form :if={@moving?} id="batch-move-form" phx-submit="move">
        <.input
          type="select"
          id="batch-move-to"
          name="to"
          value=""
          label="Move to"
          prompt="Choose where it goes"
          options={move_options(@tree, @draft)}
          required
        >
          Everything inside moves with it.
        </.input>
        <div class="flex flex-wrap gap-2">
          <.button variant={:primary}>Move item</.button>
          <.button id="batch-move-cancel" type="button" phx-click="moving" phx-value-move="false">
            Cancel
          </.button>
        </div>
      </form>
      <div :if={!@moving?}>
        <div class="flex flex-wrap gap-2">
          <.button :if={!@draft.packed} id="batch-pack" phx-click="pack">Mark packed</.button>
          <.button :if={@draft.packed} id="batch-reopen" phx-click="reopen">Reopen</.button>
          <.button id="batch-move" phx-click="moving" phx-value-move="true">Move item</.button>
        </div>
        <p :if={!@draft.packed and @parent != nil} class="hint mt-2">
          Return to {EquipmentBatchTree.title(@tree, @parent)} after packing the contents.
        </p>
      </div>
    </section>

    <p :if={@back == "review"} class="action">
      <.a id="batch-back-to-review" navigate={BatchPages.review_path(@current_team, @batch)}>Back to the review</.a>
    </p>
    <p :if={@place != :start} class="action">
      <.a id="batch-back" navigate={BatchPages.start_path(@current_team, @batch)}>Back to the batch</.a>
    </p>
    <div :if={@team_admin? and @place == :start} id="batch-admin" class="flex flex-wrap gap-2">
      <.button
        :if={@can_change?}
        id="batch-categories"
        navigate={BatchPages.categories_path(@current_team, @batch)}
      >
        Choose categories
      </.button>
      <.button
        :if={@can_change?}
        id="batch-review"
        navigate={BatchPages.review_path(@current_team, @batch)}
      >
        Review the batch
      </.button>
    </div>
    """
  end

  defp compartments?(%{place: place, parent: parent, drafts: drafts, existing: existing}),
    do: :start in [place, parent] and drafts ++ existing != []

  defp state(%{outcome: :added}, service), do: "Added to #{service}"
  defp state(%{outcome: :unknown}, service), do: "#{service} did not say whether it was added"
  defp state(%{packed: true}, _service), do: "Packed"
  defp state(_draft, _service), do: "Saved in this batch"

  attr :batch, :map, required: true
  attr :team, :map, required: true
  attr :team_admin?, :boolean, required: true

  defp closed_note(assigns) do
    ~H"""
    <p id="batch-closed" class="mb-6">
      {closed_text(@batch)}
      <.a :if={@team_admin?} navigate={BatchPages.results_path(@team, @batch)}>View results</.a>
    </p>
    """
  end

  defp closed_text(%{status: :sending}), do: "This batch is sending now, so it can't change."
  defp closed_text(%{status: :sent}), do: "This batch was sent."
  defp closed_text(_left), do: "This batch is with a team admin now, so it can't change."

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :code, :string, default: nil
  attr :packed?, :boolean, default: false
  attr :names, :list, default: nil
  attr :path, :string, required: true
  slot :inner_block

  defp inside_row(assigns) do
    ~H"""
    <li id={@id} class="flex items-center gap-3 py-3 border-b border-border-subtle">
      {render_slot(@inner_block)}
      <div class="flex-1 min-w-0">
        <span class="font-semibold block">{@title}</span>
        <span :if={@code} class="mono">{@code}</span>
        <span :if={@packed?} class="hint">Packed</span>
        <span :if={@names} id={"#{@id}-working"} class="hint block">{Service.Format.and_list(@names)} · In progress</span>
      </div>
      <.button size={:sm} navigate={@path} aria-label={"Open #{@title}"}>Open</.button>
    </li>
    """
  end
end
