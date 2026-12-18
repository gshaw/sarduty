defmodule Web.EquipmentBatchRunLive do
  use Web,
      {:live_view_narrow_layout,
       access: :team,
       view_events: ~w(type scan_failed rescan cancel-conflict validate),
       member_events: ~w(scanned typed skip-serial flag undo)}

  import Web.Components.EquipmentBatch

  alias App.Adapter.FileStore
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentLabel
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.SaveEquipmentBatchItem
  alias App.Operation.SaveEquipmentBatchPhoto
  alias App.ViewData.EquipmentBatchScan
  alias App.ViewData.EquipmentBatchTree
  alias App.ViewModel.EquipmentBatchItemFormViewModel
  alias Web.BatchPages

  # A row of like items scanned into one place of an equipment batch (#1224), a label then
  # a serial number each, named by counting on from the last. An item saves once it has
  # both, or its serial number is skipped: that's the only tone. A code that can't be read
  # or that something has stops the camera until the person says what to do, and the label
  # stays while its serial number is put right.
  def mount(%{"batch_id" => batch_id} = params, _session, socket) do
    socket = BatchPages.open(socket, batch_id, :crew, &changed/2)
    tree = socket.assigns.tree
    place = BatchPages.place(tree, params["in"])
    like = BatchPages.place(tree, "draft-#{params["like"]}")

    case {place, like} do
      {nil, _like} -> {:ok, BatchPages.to_start(socket)}
      {place, nil} -> {:ok, push_navigate(socket, to: place_path(socket.assigns, place))}
      {place, {:draft, id}} -> {:ok, start(socket, place, EquipmentBatchTree.draft(tree, id))}
    end
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  defp place_path(%{current_team: team, tree: tree}, place),
    do: BatchPages.place_path(team, tree, place)

  defp start(socket, place, like) do
    socket
    |> assign(
      page_title: "Scan more",
      place: place,
      run: like.run,
      typing?: false,
      scan_failed: false,
      photo_error: nil,
      camera?: FileStore.available?()
    )
    |> allow_upload(:photo,
      accept: ~w(image/*),
      max_entries: 1,
      max_file_size: Service.RecordFile.max_bytes(),
      auto_upload: true,
      progress: &progress/3
    )
    |> up_next(EquipmentBatchItemFormViewModel.next(like))
    |> assign_last()
  end

  defp up_next(socket, %EquipmentBatchItemFormViewModel{} = next),
    do: assign(socket, next: next, step: :label, label: nil, paused: nil, conflict: nil)

  # The last item the person added in this run, while it can still be taken back.
  defp assign_last(%{assigns: %{tree: tree, run: run, current_user: user}} = socket) do
    last = tree.drafts |> Enum.filter(&(&1.run == run and &1.user_id == user.id)) |> List.last()
    assign(socket, last: last)
  end

  defp changed(socket, batch) do
    socket = BatchPages.put(socket, batch)

    if EquipmentBatchTree.place?(socket.assigns.tree, socket.assigns.place),
      do: assign_last(socket),
      else: BatchPages.to_start(socket)
  end

  # What's read while it waits for an answer is the code still in view.
  def handle_event("scanned", _params, %{assigns: %{paused: paused, conflict: conflict}} = socket)
      when paused != nil or conflict != nil,
      do: {:noreply, socket}

  def handle_event("scanned", %{"codes" => codes}, socket), do: {:noreply, in_view(socket, codes)}

  def handle_event("typed", %{"code" => code}, socket),
    do: {:noreply, read(socket, socket.assigns.step, code)}

  def handle_event("skip-serial", _params, %{assigns: %{step: :serial}} = socket),
    do: {:noreply, save(socket, nil)}

  def handle_event("skip-serial", _params, socket), do: {:noreply, socket}

  def handle_event("type", _params, socket) do
    typing? = socket.assigns.paused != nil or not socket.assigns.typing?
    {:noreply, assign(socket, typing?: typing?, paused: nil, scan_failed: false)}
  end

  def handle_event("scan_failed", _params, socket),
    do: {:noreply, assign(socket, scan_failed: true)}

  def handle_event(event, _params, socket) when event in ["rescan", "cancel-conflict"],
    do: {:noreply, assign(socket, paused: nil, conflict: nil, typing?: false)}

  def handle_event("flag", _params, %{assigns: %{conflict: %{code: code}}} = socket),
    do: {:noreply, BatchPages.flag(socket, code)}

  def handle_event("undo", _params, %{assigns: %{last: %{id: id}}} = socket) do
    %{current_team: team, who: who, batch: batch} = socket.assigns

    case ChangeEquipmentBatch.undo(team, who, batch.id, id, DateTime.utc_now()) do
      {:ok, draft} ->
        again = %{EquipmentBatchItemFormViewModel.next(draft) | title: draft.title}

        {:noreply,
         socket
         |> BatchPages.reload()
         |> up_next(again)
         |> assign_last()
         |> put_flash(:info, "Took back #{draft.title}.")
         |> keep_place()}

      {:error, reason} ->
        {:noreply, socket |> BatchPages.refused(reason) |> assign_last()}
    end
  end

  def handle_event("undo", _params, socket), do: {:noreply, socket}

  def handle_event("validate", _params, socket),
    do: {:noreply, BatchPages.drop_bad_photos(socket, [:photo])}

  # The camera gives every new code in view, in no order, and an item's label and serial
  # number are often in view together. A label the team printed says which is which, even
  # when the serial number was read first. Without one it takes a code only on its own.
  defp in_view(%{assigns: %{step: :label}} = socket, codes) do
    case {printed(socket, codes), codes} do
      {[label], _codes} -> label_then(socket, label, List.delete(codes, label))
      {[], [label]} -> read(socket, :label, label)
      _unclear -> pause(socket, "More than 1 code in view. Show only the team label.")
    end
  end

  defp in_view(%{assigns: %{step: :serial, label: label}} = socket, codes) do
    case Enum.reject(codes, &same?(&1, label)) do
      [] -> socket
      others -> beside_label(socket, others, printed(socket, [label | others]))
    end
  end

  defp beside_label(%{assigns: %{label: label}} = socket, codes, [printed]) when printed != label,
    do: label_then(socket, printed, [label | codes])

  defp beside_label(socket, [code], printed) do
    if code in printed,
      do: pause(socket, "This is a team label. Show only the serial number."),
      else: read(socket, :serial, code)
  end

  defp beside_label(socket, _codes, _printed),
    do: pause(socket, "More than 1 code in view. Show only the serial number.")

  # Postgres refuses a null character in text, which a scanner can send.
  defp printed(%{assigns: %{current_team: team}}, codes),
    do: EquipmentLabel.reserved(team.id, Enum.reject(codes, &EquipmentBatchScan.unreadable?/1))

  defp label_then(socket, label, rest) do
    case read(assign(socket, step: :label, label: nil), :label, label) do
      %{assigns: %{step: :serial}} = socket -> in_view(socket, rest)
      stopped -> stopped
    end
  end

  defp same?(code, other), do: EquipmentItem.claim_key(code) == EquipmentItem.claim_key(other)

  defp read(socket, step, code) do
    if EquipmentBatchScan.unreadable?(code),
      do: pause(socket, unreadable_text()),
      else: take(socket, step, String.trim(code))
  end

  defp take(%{assigns: %{tree: tree, place: place}} = socket, :label, code) do
    case EquipmentBatchScan.conflict(tree, place, code) do
      nil -> assign(socket, label: code, step: :serial, paused: nil, typing?: false)
      %{flag?: true} = conflict -> socket |> assign(conflict: conflict) |> sound(:error)
      %{kind: :item, item: item} -> pause(socket, EquipmentItem.code_taken_text(item))
      %{kind: :many} -> pause(socket, "More than 1 item uses this barcode.")
      _draft -> pause(socket, "This barcode is already in use.")
    end
  end

  defp take(%{assigns: %{tree: tree, run: run}} = socket, :serial, code) do
    case Enum.find(tree.drafts, &(&1.run == run and &1.serial != nil and same?(&1.serial, code))) do
      nil -> save(socket, code)
      %{title: title} -> pause(socket, "#{title} has this serial number.")
    end
  end

  defp pause(socket, text), do: socket |> assign(paused: text, typing?: false) |> sound(:error)
  defp sound(socket, sound), do: push_event(socket, "scan-sound", %{sound: sound})

  defp save(socket, serial) do
    %{current_team: team, who: who, batch: batch, place: place, next: next} = socket.assigns

    params = %{
      "title" => next.title,
      "category" => next.category,
      "brand" => next.brand,
      "model" => next.model,
      "barcode" => socket.assigns.label,
      "serial" => serial
    }

    opts = [like: like_draft(socket.assigns)]

    case SaveEquipmentBatchItem.add(team, who, batch.id, place, params, DateTime.utc_now(), opts) do
      {:ok, draft} -> saved(socket, draft)
      {:error, %Ecto.Changeset{} = changeset} -> changeset_error(socket, changeset)
      {:error, reason} -> BatchPages.refused(socket, reason)
    end
  end

  # Any item still in the run, so the next one joins it: the last may be taken back.
  defp like_draft(%{tree: tree, run: run}),
    do: Enum.find_value(tree.drafts, &if(&1.run == run, do: &1.id))

  defp saved(socket, draft) do
    socket
    |> BatchPages.reload()
    |> assign(run: draft.run, typing?: false, photo_error: nil)
    |> up_next(EquipmentBatchItemFormViewModel.next(draft))
    |> assign_last()
    |> sound(:ok)
    |> keep_place()
  end

  # Someone may have taken the label since it was read, so the pair starts again.
  defp changeset_error(socket, changeset) do
    [{_field, {text, _opts}} | _rest] = changeset.errors
    socket |> assign(step: :label, label: nil) |> pause(text)
  end

  # So a page reopened goes on from here.
  defp keep_place(%{assigns: %{last: nil}} = socket), do: socket

  defp keep_place(
         %{assigns: %{current_team: team, tree: tree, place: place, last: last}} = socket
       ),
       do: push_patch(socket, to: BatchPages.run_path(team, tree, place, last.id), replace: true)

  defp progress(:photo, entry, socket) do
    if entry.done?,
      do: {:noreply, add_photo(socket, entry)},
      else: {:noreply, assign(socket, photo_error: nil)}
  end

  defp add_photo(%{assigns: %{last: last}} = socket, entry) do
    %{current_team: team, who: who, batch: batch} = socket.assigns

    with {:ok, prepared} <- BatchPages.take_photo(socket, entry),
         {:ok, _photo} <-
           SaveEquipmentBatchPhoto.add(
             team,
             who,
             batch.id,
             last.id,
             prepared,
             DateTime.utc_now()
           ) do
      socket |> BatchPages.reload() |> assign_last() |> put_flash(:info, "Added the photo.")
    else
      {:error, reason} -> assign(socket, photo_error: ChangeEquipmentBatch.error_text(reason))
    end
  end

  def render(assigns) do
    ~H"""
    <.code_conflict
      :if={@conflict}
      team={@current_team}
      tree={@tree}
      place={@place}
      conflict={@conflict}
    />
    <div :if={!@conflict}>
      <.batch_path team={@current_team} tree={@tree} place={@place} to />
      <h1 class="title">Next up is {@next.title}</h1>
      <p id="run-next" class="mb-4">
        <span :if={model = EquipmentItem.model_label(@next)}>{model} · </span>
        <.a
          id="run-change"
          navigate={BatchPages.add_path(@current_team, @tree, @place, change(assigns))}
        >Change</.a>
      </p>

      <div :if={@paused} id="run-paused" class="mb-6">
        <.band kind={:warning} role="alert" title={@paused} class="mb-2">
          {if @step == :serial, do: "Label #{@label} is kept."}
        </.band>
        <div class="flex flex-wrap gap-2">
          <.button id="scan-again" variant={:primary} phx-click="rescan">Scan again</.button>
          <.button id="type-code" phx-click="type">Type code</.button>
          <.button :if={@step == :serial} id="skip-serial" phx-click="skip-serial">
            Skip serial number
          </.button>
          <.button id="stop-scanning" navigate={place_path(assigns, @place)}>Stop scanning</.button>
        </div>
      </div>

      <div :if={!@paused}>
        <p id="run-step" role="status" class="font-semibold mb-2">
          {if @step == :label, do: "Scan the team label", else: "Scan the serial number"}
        </p>
        <p :if={@step == :serial} id="run-label" class="hint mb-2">Label {@label}</p>
        <.code_reader
          id="run-scanner"
          label="Use camera"
          typing?={@typing?}
          scan_failed={@scan_failed}
          each_once
          code_label={if @step == :label, do: "Barcode", else: "Serial number"}
        >
          <:actions>
            <.button :if={@step == :serial} id="skip-serial" type="button" phx-click="skip-serial">
              Skip serial number
            </.button>
            <.button id="stop-scanning" navigate={place_path(assigns, @place)}>Stop scanning</.button>
          </:actions>
        </.code_reader>
      </div>

      <section :if={@last} id="run-last">
        <p class="font-semibold" role="status">
          {@last.title} saved<span :if={@last.barcode}> · {@last.barcode}</span>
        </p>
        <p :if={@last.serial} class="hint">Serial number {@last.serial}</p>
        <p :if={@last.photos != []} id="run-last-photos" class="hint">
          {photos(length(@last.photos))}
        </p>
        <form :if={@camera?} id="run-photo-form" phx-change="validate" phx-submit="validate">
          <.live_file_input upload={@uploads.photo} class="sr-only" />
        </form>
        <p :if={@photo_error} id="photo-error" role="alert" class="text-danger-text">
          {@photo_error} Try again.
        </p>
        <div class="flex flex-wrap gap-2 mt-2">
          <label :if={@camera?} id="run-add-photo" for={@uploads.photo.ref} class="btn">Add photo</label>
          <.button id="run-undo" phx-click="undo">Undo last item</.button>
        </div>
      </section>
    </div>
    """
  end

  defp change(assigns) do
    like = like_draft(assigns)
    last = assigns.last

    Enum.reject([like: (last && last.id) || like, code: assigns.label], fn {_key, value} ->
      value == nil
    end)
  end
end
