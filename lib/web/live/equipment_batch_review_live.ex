defmodule Web.EquipmentBatchReviewLive do
  use Web, :live_view_app_layout

  import Web.Components.EquipmentBatch

  alias App.Adapter.D4H
  alias App.Model.EquipmentBatchItem
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.SendEquipmentBatch
  alias App.ViewData.EquipmentBatchTree
  alias Web.BatchPages

  # Review the batch (#1224): everything a send adds, where each item goes, and what has
  # to be put right first. A team admin sends exactly what it shows, so it never changes
  # under them: once someone changes the batch, it says so and the send waits until they
  # look at it again.
  def mount(%{"batch_id" => batch_id}, _session, socket) do
    socket = BatchPages.open(socket, batch_id, :admin, &changed/2)

    if socket.assigns.can_change?,
      do: {:ok, socket |> assign(folded: MapSet.new()) |> review()},
      else: {:ok, push_navigate(socket, to: results_path(socket))}
  end

  defp results_path(%{assigns: %{current_team: team, batch: batch}}),
    do: BatchPages.results_path(team, batch)

  defp review(%{assigns: %{tree: tree, batch: batch}} = socket) do
    assign(socket,
      page_title: "Review #{batch.name}",
      stale?: false,
      fingerprint: EquipmentBatchTree.fingerprint(tree),
      problems: EquipmentBatchTree.problems(tree),
      unsent: EquipmentBatchTree.unsent(tree),
      photos: EquipmentBatchTree.unsent_photos(tree),
      setups: EquipmentBatchTree.needed_setups(tree)
    )
  end

  # A photo's virus check settles without a change to the batch, so it just shows.
  defp changed(%{assigns: %{batch: %{version: version}}} = socket, %{version: version} = batch),
    do: if(socket.assigns.stale?, do: socket, else: socket |> BatchPages.put(batch) |> review())

  defp changed(socket, %{status: :sending}), do: push_navigate(socket, to: results_path(socket))
  defp changed(socket, _batch), do: assign(socket, stale?: true)

  def handle_event("latest", _params, socket),
    do: {:noreply, socket |> BatchPages.reload() |> review()}

  def handle_event("fold", %{"id" => id}, socket) do
    id = String.to_integer(id)

    {:noreply,
     update(socket, :folded, fn folded ->
       if id in folded, do: MapSet.delete(folded, id), else: MapSet.put(folded, id)
     end)}
  end

  def handle_event("send", _params, socket) do
    %{current_team: team, who: who, batch: batch, fingerprint: fingerprint} = socket.assigns

    case SendEquipmentBatch.call(
           team,
           who,
           batch,
           batch.version,
           fingerprint,
           DateTime.utc_now()
         ) do
      {:ok, _batch} ->
        {:noreply, push_navigate(socket, to: results_path(socket))}

      {:error, reason} when reason in [:sending, :closed] ->
        {:noreply,
         socket
         |> put_flash(:error, ChangeEquipmentBatch.error_text(reason))
         |> push_navigate(to: results_path(socket))}

      {:error, reason} ->
        {:noreply, socket |> BatchPages.refused(reason) |> review()}
    end
  end

  defp rows(tree, folded) do
    {rows, _hidden_under} =
      tree
      |> EquipmentBatchTree.walk()
      |> Enum.flat_map_reduce(nil, fn %{draft: draft, level: level} = row, hidden_under ->
        cond do
          hidden_under != nil and level > hidden_under -> {[], hidden_under}
          draft.id in folded -> {[row], level}
          true -> {[row], nil}
        end
      end)

    Enum.map(rows, &Map.put(&1, :holds?, holds?(tree, &1.draft)))
  end

  defp holds?(tree, draft), do: Enum.any?(tree.drafts, &(&1.parent_id == draft.id))

  defp indent(0), do: nil
  defp indent(level), do: "padding-left: #{min(level, 6) * 1.5}rem"

  defp ready?(assigns), do: EquipmentBatchTree.clear?(assigns.problems) and not assigns.stale?

  defp confirm(%{unsent: unsent, photos: photos, setups: setups}) do
    count = length(unsent)
    who = unsent |> Enum.map(&EquipmentBatchTree.counted_title/1) |> names_or_count(items(count))

    lines =
      if(photos == [], do: [], else: [photos(length(photos)) <> "."]) ++
        Enum.map(setups, &"#{setup_word(&1.kind)}: #{&1.title}.")

    %{
      "data-confirm" => "Send #{who}?",
      "data-confirm-list" => Jason.encode!(lines),
      "data-confirm-button" => "Send #{items(count)}"
    }
    |> Map.merge(confirm_check(count, "I understand this adds #{items(count)}."))
  end

  defp setup_word(:place), do: "New place"
  defp setup_word(:group), do: "New group"
  defp setup_word(:category), do: "New category"

  def render(assigns) do
    assigns = assign(assigns, rows: rows(assigns.tree, assigns.folded), ready?: ready?(assigns))

    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={~p"/teams/#{@current_team}/equipment"} />
      <:item label={@batch.name} path={BatchPages.start_path(@current_team, @batch)} />
      <:item label="Review" />
    </.breadcrumbs>
    <h1 class="title">{@page_title}</h1>
    <p id="batch-totals" class="lead">
      {EquipmentBatchTree.path_text(@tree, :start)} ·
      <.batch_counts id="batch-counts" drafts={length(@unsent)} photos={length(@photos)} />
    </p>

    <.banner
      :if={@stale?}
      id="batch-stale"
      kind={:warning}
      title={ChangeEquipmentBatch.error_text(:batch_changed)}
    >
      <.a id="batch-latest" href="#" phx-click="latest">Show the latest</.a>
    </.banner>
    <.banner
      :if={@batch.send_error && !@stale?}
      id="batch-send-error"
      kind={:danger}
      title="The last send stopped"
    >
      {@batch.send_error}
    </.banner>
    <.banner
      :if={@problems.batch != []}
      id="batch-problems"
      kind={:warning}
      title="Correct this before you send"
    >
      <p :for={text <- @problems.batch}>{text}</p>
      <p :if={@batch.status == :needs_attention}>
        <.a navigate={BatchPages.results_path(@current_team, @batch)}>View results</.a>
      </p>
    </.banner>

    <.row_count count={length(@rows)} noun="items" id="batch-review-count" />
    <.table :if={@rows != []} id="batch-review" rows={@rows} row_id={&"row-#{&1.draft.id}"}>
      <:col :let={row} label="Item">
        <div class="flex items-center gap-2" style={indent(row.level)}>
          <button
            :if={row.holds?}
            type="button"
            id={"fold-#{row.draft.id}"}
            class="batch-fold"
            phx-click="fold"
            phx-value-id={row.draft.id}
            aria-expanded={to_string(row.draft.id not in @folded)}
            aria-label={"What's inside #{row.draft.title}"}
          >
            <.icon name={if row.draft.id in @folded, do: "chevron-right", else: "chevron-down"} />
          </button>
          <.batch_photo
            team={@current_team}
            photo={picture(row.draft)}
            of={row.draft.title}
            size={:sm}
          />
          <div class="batch-name">
            <.item_cell
              item={%{id: row.draft.id, title: EquipmentBatchTree.counted_title(row.draft)}}
              path={item_path(@current_team, @tree, row)}
              link={row.path != nil}
              status={false}
            />
          </div>
        </div>
        <p
          :for={text <- Map.get(@problems.drafts, row.draft.id, [])}
          class="text-danger-text mb-0"
          style={indent(row.level)}
        >
          {text}
        </p>
      </:col>
      <:col :let={row} label="Category">
        {if category = EquipmentBatchTree.category(@tree, row.draft), do: category.title}
      </:col>
      <:col :let={row} label="Barcode" class="w-px whitespace-nowrap">{row.draft.barcode}</:col>
      <:col :let={row} label="Serial number" class="w-px whitespace-nowrap">{row.draft.serial}</:col>
      <:col :let={row} label="" class="w-px whitespace-nowrap">
        <span :if={EquipmentBatchItem.open?(row.draft)} class="flex gap-3">
          <.a
            id={"change-#{row.draft.id}"}
            navigate={BatchPages.edit_path(@current_team, @tree, row.draft.id, back: "review")}
            aria-label={"Change #{row.draft.title}"}
          >Change</.a>
          <.a
            id={"move-#{row.draft.id}"}
            navigate={move_path(@current_team, @tree, row.draft)}
            aria-label={"Move #{row.draft.title}"}
          >Move</.a>
        </span>
        <span :if={row.draft.outcome == :added} class="hint">Added</span>
      </:col>
    </.table>

    <div class="grid items-start gap-x-12 gap-y-6 md:grid-cols-2 mt-6">
      <section id="batch-send">
        <h2 class="subheading">Before you send</h2>
        <p class="mb-4">
          New items start in service. After you send, change names, categories, serial numbers, and locations in {@service}.
        </p>
        <div class="flex flex-wrap gap-2">
          <.button
            id="send-batch"
            variant={:success}
            phx-click="send"
            phx-disable-with="Sending…"
            disabled={!@ready?}
            {if @ready?, do: confirm(assigns), else: %{}}
          >
            Send {items(length(@unsent))}
          </.button>
          <.button id="keep-draft" navigate={~p"/teams/#{@current_team}/equipment"}>
            Keep draft
          </.button>
        </div>
        <p :if={!@ready? and !@stale?} id="send-waits" class="hint mt-2">
          Correct what's marked in red first.
        </p>
      </section>

      <section :if={@tree.flags != []} id="batch-flags">
        <h2 class="subheading">Found somewhere else</h2>
        <ul>
          <li :for={flag <- @tree.flags} id={"flag-#{flag.id}"} class="mb-4">
            <strong>{flag.title}</strong> · <span class="mono">{flag.code}</span>
            <span class="hint block">{flag.recorded_place} · Found in {flag.found_place}</span>
            <span class="hint block">Left out of this batch.</span>
            <.a external href={D4H.equipment_url(@current_team, flag)}>Open in {@service}</.a>
          </li>
        </ul>
      </section>
    </div>
    """
  end

  defp item_path(_team, _tree, %{path: nil}), do: nil

  defp item_path(team, tree, %{draft: draft}),
    do: BatchPages.place_path(team, tree, {:draft, draft.id}, back: "review")

  # A draft with no way to the start has no page to move it from but its own.
  defp move_path(team, tree, draft),
    do: BatchPages.place_path(team, tree, {:draft, draft.id}, move: true, back: "review")
end
