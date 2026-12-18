defmodule Web.EquipmentBatchResultsLive do
  use Web, :live_view_narrow_layout

  import Web.Components.EquipmentBatch

  alias App.Model.EquipmentBatchSetup
  alias App.Model.Team
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.RecoverEquipmentBatch
  alias App.Operation.RetryBatchPhoto
  alias App.Operation.RunEquipmentBatch
  alias App.ViewData.EquipmentBatchTree
  alias Web.BatchPages

  # How a batch's send went (#1224): what D4H has, what's left and why, and what it never
  # answered for. The send runs on its own, so this page only watches it, and opening it
  # again never sends anything. Find in D4H settles an item D4H may have; Retry photo
  # looks for the photo before it sends it.
  def mount(%{"batch_id" => batch_id}, _session, socket) do
    socket = BatchPages.open(socket, batch_id, :admin, &changed/2)

    {:ok,
     socket
     |> assign(
       page_title: socket.assigns.batch.name,
       items?: false,
       finding: nil,
       found: nil,
       watching: nil
     )
     |> load()}
  end

  # A send that wrote nothing put the batch back to a draft, which its review explains.
  defp load(%{assigns: %{batch: %{status: :draft}}} = socket) do
    %{current_team: team, batch: batch} = socket.assigns
    push_navigate(socket, to: BatchPages.review_path(team, batch))
  end

  defp load(%{assigns: %{tree: tree}} = socket) do
    added = Enum.filter(tree.drafts, &(&1.outcome == :added))

    socket
    |> assign(
      added: added,
      left: left(tree),
      photos:
        for(draft <- added, photo <- draft.photos, photo.state != :refused, do: {draft, photo}),
      containers: containers(tree, added)
    )
    |> watch()
  end

  # A group or category nothing left uses isn't waiting on anyone.
  defp left(tree) do
    needed = tree |> EquipmentBatchTree.needed_setups() |> MapSet.new(& &1.id)
    setups = Enum.filter(tree.setups, &(&1.id in needed or &1.outcome in [:unknown, :sending]))
    setups ++ Enum.reject(tree.drafts, &(&1.outcome == :added))
  end

  defp containers(tree, added) do
    parents = MapSet.new(added, & &1.parent_id)
    for %{id: id, d4h_id: d4h_id} <- added, id in parents, item = tree.copy[d4h_id], do: item
  end

  # A send on this server can die without a word, and this page settles it then. One on
  # the other server is settled when a page next opens the batch.
  defp watch(%{assigns: %{batch: batch, watching: watching}} = socket) do
    case connected?(socket) && RunEquipmentBatch.pid(batch) do
      pid when is_pid(pid) and pid != watching ->
        Process.monitor(pid)
        assign(socket, watching: pid)

      _watched_or_none ->
        socket
    end
  end

  defp changed(socket, batch), do: socket |> BatchPages.put(batch) |> load()

  def handle_info(
        {:DOWN, _monitor, :process, pid, _reason},
        %{assigns: %{watching: pid}} = socket
      ) do
    batch = RunEquipmentBatch.settle(socket.assigns.batch)
    {:noreply, socket |> assign(watching: nil) |> changed(batch)}
  end

  def handle_info({:DOWN, _monitor, :process, _pid, _reason}, socket), do: {:noreply, socket}

  def handle_event("items", _params, socket), do: {:noreply, update(socket, :items?, &(!&1))}

  def handle_event("find", %{"step" => step}, %{assigns: %{finding: nil}} = socket) do
    %{current_team: team, who: who, batch: batch} = socket.assigns
    step = step(step)

    {:noreply,
     socket
     |> assign(finding: step, found: nil)
     |> start_async(:find, fn ->
       RecoverEquipmentBatch.find(team, who, batch.id, step, DateTime.utc_now())
     end)}
  end

  def handle_event("find", _params, socket), do: {:noreply, socket}

  def handle_event("match", %{"id" => id}, %{assigns: %{found: %{step: step}}} = socket),
    do: settle(socket, &RecoverEquipmentBatch.match(&1, &2, &3, step, String.to_integer(id), &4))

  def handle_event("missing", _params, %{assigns: %{found: %{step: step}}} = socket),
    do: settle(socket, &RecoverEquipmentBatch.missing(&1, &2, &3, step, &4))

  def handle_event(event, _params, socket) when event in ["match", "missing"],
    do: {:noreply, socket}

  def handle_event("cancel-find", _params, socket), do: {:noreply, assign(socket, found: nil)}

  def handle_event("retry-photo", %{"photo" => id}, socket) do
    %{current_team: team, who: who, batch: batch} = socket.assigns
    id = String.to_integer(id)

    case RetryBatchPhoto.call(team, who, batch, id, DateTime.utc_now()) do
      {:ok, _photo} -> {:noreply, socket |> BatchPages.reload() |> load()}
      {:error, reason} -> {:noreply, socket |> BatchPages.refused(reason) |> load()}
    end
  end

  defp step("item-" <> id), do: {:item, String.to_integer(id)}
  defp step("setup-" <> id), do: {:setup, String.to_integer(id)}

  defp settle(socket, fun) do
    %{current_team: team, who: who, batch: batch} = socket.assigns

    case fun.(team, who, batch.id, DateTime.utc_now()) do
      {:ok, _record} ->
        {:noreply, socket |> assign(found: nil) |> BatchPages.reload() |> load()}

      {:error, reason} ->
        {:noreply, socket |> assign(found: nil) |> BatchPages.refused(reason) |> load()}
    end
  end

  def handle_async(:find, {:ok, result}, %{assigns: %{finding: step}} = socket) do
    socket = assign(socket, finding: nil)

    case result do
      {:ok, candidates} ->
        {:noreply, assign(socket, found: %{step: step, candidates: candidates})}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, ChangeEquipmentBatch.error_text(reason))}
    end
  end

  def handle_async(:find, {:exit, _reason}, socket) do
    text = "SAR Duty could not look in #{socket.assigns.service}. Try again."
    {:noreply, socket |> assign(finding: nil) |> put_flash(:error, text)}
  end

  defp gone(photos),
    do: Enum.count(photos, fn {_draft, photo} -> photo.outcome == :added end)

  defp left_photos(photos),
    do: Enum.filter(photos, fn {_draft, photo} -> photo.outcome != :added end)

  defp unsettled?(left), do: Enum.any?(left, &(&1.outcome in [:unknown, :sending]))

  def render(%{batch: %{status: :draft}} = assigns), do: ~H""

  def render(assigns) do
    assigns =
      assign(assigns,
        sending?: assigns.batch.status == :sending,
        total: length(assigns.tree.drafts),
        left_photos: left_photos(assigns.photos)
      )

    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={~p"/teams/#{@current_team}/equipment"} />
      <:item label={@batch.name} path={BatchPages.start_path(@current_team, @batch)} />
      <:item label="Results" />
    </.breadcrumbs>
    <h1 class="title">{@page_title}</h1>

    <div :if={@sending?} id="batch-sending" role="status" class="mb-6">
      <.spinner>Sending {length(@added)} of {items(@total)}…</.spinner>
      <p class="hint mt-2">You can close this page. The send goes on.</p>
    </div>

    <.banner
      :if={!@sending?}
      id="batch-result"
      kind={if @left == [], do: :success, else: :warning}
      title={"#{items(length(@added))} added"}
    >
      {length(@added)} of {items(@total)} {if @total == 1, do: "is", else: "are"} in {@service}.
      <span :if={@photos != []} id="batch-photos-sent">
        {gone(@photos)} of {photos(length(@photos))} went through.
      </span>
    </.banner>

    <section :if={!@sending? and @left != []} id="batch-left" class="mb-6">
      <h2 class="heading">Left to send</h2>
      <.row_count count={length(@left)} noun="left" id="batch-left-count" />
      <ul>
        <li :for={step <- @left} id={dom_id(step)} class="py-3 border-b border-border-subtle">
          <strong>{name(step)}</strong>
          <span :if={where = where(@tree, step)} class="hint block">{where}</span>
          <span class="block">{reason(step)}</span>
          <div :if={step.outcome == :unknown} class="mt-2">
            <.button
              :if={!@found or @found.step != step_of(step)}
              id={"find-#{dom_id(step)}"}
              size={:sm}
              phx-click="find"
              phx-value-step={dom_id(step)}
              phx-disable-with="Looking…"
              disabled={@finding != nil}
            >
              {if @finding == step_of(step), do: "Looking…", else: "Find in #{@service}"}
            </.button>
            <.matches
              :if={@found && @found.step == step_of(step)}
              step={step}
              candidates={@found.candidates}
              service={@service}
            />
          </div>
        </li>
      </ul>
      <p :if={unsettled?(@left)} id="batch-unsettled" class="hint mt-2">
        {@service} may have an item it did not answer for. Find it before you send the rest.
      </p>
      <div class="mt-4">
        <.button id="review-rest" navigate={BatchPages.review_path(@current_team, @batch)}>
          Review the rest
        </.button>
      </div>
    </section>

    <section :if={!@sending? and @left_photos != []} id="batch-photos-left" class="mb-6">
      <h2 class="heading">{photos(length(@left_photos))} left to send</h2>
      <ul>
        <li
          :for={{draft, photo} <- @left_photos}
          id={"photo-#{photo.id}"}
          class="py-3 border-b border-border-subtle"
        >
          <div class="flex items-start gap-3">
            <.batch_photo team={@current_team} photo={photo} of={draft.title} size={:lg} />
            <div class="min-w-0">
              <strong>{draft.title}</strong>
              <span :if={draft.barcode}> · <span class="mono">{draft.barcode}</span></span>
              <span class="hint block">{where(@tree, draft)}</span>
              <.a
                :if={item = @tree.copy[draft.d4h_id]}
                navigate={~p"/teams/#{@current_team}/equipment/#{item.id}"}
              >View item</.a>
            </div>
          </div>
          <p class="mt-2">{photo_reason(photo)} The photo is saved in SAR Duty.</p>
          <.button
            :if={photo.state == :ready}
            id={"retry-photo-#{photo.id}"}
            class="mt-2"
            variant={:primary}
            phx-click="retry-photo"
            phx-value-photo={photo.id}
            phx-disable-with="Looking…"
            disabled={photo.outcome == :sending}
          >
            Retry photo
          </.button>
        </li>
      </ul>
    </section>

    <div :if={!@sending?} class="flex flex-wrap gap-2 mb-6">
      <.button id="finish-later" navigate={~p"/teams/#{@current_team}/equipment"}>
        {if @batch.status == :sent, do: "Back to equipment", else: "Finish later"}
      </.button>
      <.button
        :if={@containers != [] and Team.checklists?(@current_team)}
        id="set-up-checks"
        navigate={
          ~p"/teams/#{@current_team}/checks/new?#{[contents: true, items: Enum.map_join(@containers, ",", & &1.id)]}"
        }
      >
        Set up contents checks
      </.button>
    </div>

    <section :if={@added != []} id="batch-added">
      <p class="action">
        <.a id="view-items" href="#" phx-click="items" aria-expanded={to_string(@items?)}>{items_link(
          assigns
        )}</.a>
      </p>
      <ul :if={@items?} id="batch-added-items" class="mt-2">
        <li :for={draft <- @added} id={"added-#{draft.id}"} class="py-1">
          <.a
            :if={item = @tree.copy[draft.d4h_id]}
            navigate={~p"/teams/#{@current_team}/equipment/#{item.id}"}
          >{EquipmentBatchTree.counted_title(draft)}</.a>
          <span :if={!@tree.copy[draft.d4h_id]}>
            {EquipmentBatchTree.counted_title(draft)}
            <span class="hint">It shows here after the next refresh.</span>
          </span>
        </li>
      </ul>
    </section>
    """
  end

  attr :step, :map, required: true
  attr :candidates, :list, required: true
  attr :service, :string, required: true

  # What the service has that could be it. Saying it's missing is offered only with none.
  defp matches(assigns) do
    ~H"""
    <div id="matches">
      <p :if={@candidates == []} class="mb-2">{@service} has nothing like {@step.title} now.</p>
      <p :if={@candidates != []} class="mb-2">Is it one of these?</p>
      <ul :if={@candidates != []} class="mb-2">
        <li
          :for={found <- @candidates}
          id={"match-#{found.d4h_id}"}
          class="flex items-center gap-3 py-2"
        >
          <div class="flex-1 min-w-0">
            <span class="block">{found.title}</span>
            <span :if={found.detail} class="hint">{found.detail}</span>
          </div>
          <.button
            id={"use-match-#{found.d4h_id}"}
            size={:sm}
            phx-click="match"
            phx-value-id={found.d4h_id}
            phx-disable-with="Saving…"
            aria-label={"Use #{found.title}"}
          >
            Use this one
          </.button>
        </li>
      </ul>
      <div class="flex flex-wrap gap-2">
        <.button
          :if={@candidates == []}
          id="confirm-missing"
          size={:sm}
          phx-click="missing"
          phx-disable-with="Saving…"
        >
          I checked. It is missing.
        </.button>
        <.button id="cancel-find" size={:sm} phx-click="cancel-find">Cancel</.button>
      </div>
    </div>
    """
  end

  defp step_of(%EquipmentBatchSetup{id: id}), do: {:setup, id}
  defp step_of(%{id: id}), do: {:item, id}

  defp dom_id(step) do
    {kind, id} = step_of(step)
    "#{kind}-#{id}"
  end

  defp name(%EquipmentBatchSetup{kind: kind, title: title}),
    do: "#{setup_word(kind)} #{title}"

  defp name(draft), do: EquipmentBatchTree.counted_title(draft)

  defp setup_word(:place), do: "Place"
  defp setup_word(:group), do: "Group"
  defp setup_word(:category), do: "Category"

  defp where(_tree, %EquipmentBatchSetup{}), do: nil

  defp where(tree, draft) do
    with place when place != nil <- EquipmentBatchTree.parent(tree, {:draft, draft.id}),
         do: EquipmentBatchTree.path_text(tree, place)
  end

  defp reason(%{failure: text}) when is_binary(text), do: text
  defp reason(_step), do: "Not sent yet."

  defp photo_reason(%{outcome: :sending}), do: "Looking for it now."
  defp photo_reason(%{failure: text}) when is_binary(text), do: text
  defp photo_reason(_photo), do: "It has not been sent."

  defp items_link(%{items?: true}), do: "Hide the items"
  defp items_link(%{added: added}), do: "View all #{items(length(added))}"
end
