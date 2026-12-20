defmodule Web.EquipmentBatchItemFormLive do
  use Web,
      {:live_view_narrow_layout,
       access: :team,
       view_events: ~w(validate scan stop-scan details scan_failed retake scanned rescan
            cancel-conflict),
       member_events: ~w(save delete flag)}

  import Web.Components.EquipmentBatch
  import Web.Components.Scanner

  alias App.Adapter.FileStore
  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentItem
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.SaveEquipmentBatchItem
  alias App.Operation.SaveEquipmentBatchPhoto
  alias App.ViewData.EquipmentBatchScan
  alias App.ViewData.EquipmentBatchTree
  alias App.ViewModel.EquipmentBatchItemFormViewModel
  alias App.ViewModel.EquipmentItemFormViewModel
  alias Web.BatchPages

  @labels %{
    "title" => "Name",
    "category" => "Category",
    "barcode" => "Barcode",
    "serial" => "Serial number",
    "quantity" => "Quantity",
    "brand" => "Brand",
    "model" => "Model",
    "expires_on" => "Expires",
    "notes" => "Notes"
  }

  # Adding an item to a place in an equipment batch (#1224), or changing one before it's
  # sent. A new item's photos wait on the page until it saves; a saved item's are kept as
  # they're taken. A code scanned or typed that something has stops on what to do with it,
  # with the rest of the form as it was.
  def mount(%{"batch_id" => batch_id} = params, _session, socket) do
    socket = BatchPages.open(socket, batch_id, :crew, &changed/2)

    case start(socket.assigns, params) do
      nil -> {:ok, BatchPages.to_start(socket)}
      {place, draft, form, like} -> {:ok, open_form(socket, {place, draft, form, like}, params)}
    end
  end

  defp start(%{live_action: :new, tree: tree}, params) do
    with place when place != nil <- BatchPages.place(tree, params["in"]) do
      like = like_draft(tree, params["like"])

      form =
        if like,
          do: EquipmentBatchItemFormViewModel.next(like),
          else: %EquipmentBatchItemFormViewModel{}

      {place, nil, %{form | barcode: params["code"]}, like && like.id}
    end
  end

  defp start(%{live_action: :edit, tree: tree}, %{"id" => id}) do
    with {:draft, id} <- BatchPages.place(tree, "draft-#{id}"),
         draft = EquipmentBatchTree.draft(tree, id),
         true <- EquipmentBatchItem.open?(draft) do
      place = EquipmentBatchTree.parent(tree, {:draft, id})
      {place, draft, EquipmentBatchItemFormViewModel.from_draft(draft), nil}
    else
      _sent_or_gone -> nil
    end
  end

  defp like_draft(_tree, nil), do: nil

  defp like_draft(tree, id) do
    with {:draft, id} <- BatchPages.place(tree, "draft-#{id}"),
         do: EquipmentBatchTree.draft(tree, id)
  end

  defp open_form(socket, {place, draft, form, like}, params) do
    items = EquipmentItem.get_all(socket.assigns.current_team.id)

    socket
    |> assign(
      page_title: page_title(socket.assigns.tree, place, draft),
      place: place,
      draft: draft,
      form_data: form,
      like: like,
      back: params["back"],
      items: items,
      details?: form.brand != nil or form.expires_on != nil or form.notes != nil,
      scanning: nil,
      scan_failed: false,
      conflict: nil,
      clashes: [],
      photos: [],
      retaking: nil,
      photo_error: nil,
      camera?: FileStore.available?()
    )
    |> allow_photo(:photo, 10)
    |> allow_photo(:retake, 1)
    |> assign_form(form_changeset(socket.assigns.tree, draft, form, %{}))
    |> check_first_code(form.barcode, draft)
  end

  # A label scanned on the place's page arrives as the new item's, so it's read here as if
  # it was scanned here.
  defp check_first_code(socket, code, nil) when is_binary(code),
    do: take_code(socket, :barcode, code)

  defp check_first_code(socket, _code, _draft), do: socket

  defp allow_photo(socket, name, count) do
    allow_upload(socket, name,
      accept: ~w(image/*),
      max_entries: count,
      max_file_size: Service.RecordFile.max_bytes(),
      auto_upload: true,
      progress: &progress/3
    )
  end

  defp page_title(tree, place, nil), do: "Add to #{EquipmentBatchTree.title(tree, place)}"
  defp page_title(_tree, _place, draft), do: "Change #{draft.title}"

  defp form_changeset(tree, draft, form, params),
    do: SaveEquipmentBatchItem.changeset(tree, draft, form, params)

  defp assign_form(socket, changeset), do: assign(socket, form: to_form(changeset, as: "form"))

  # What someone else did reaches the path, the categories, and a saved item's photos. The
  # fields stay as typed, and a save of a draft changed since is refused then.
  defp changed(socket, batch) do
    socket = BatchPages.put(socket, batch)
    %{tree: tree, place: place, draft: draft} = socket.assigns
    now = if draft, do: EquipmentBatchTree.draft(tree, draft.id)

    cond do
      draft != nil and now == nil -> BatchPages.to_start(socket)
      draft == nil and not EquipmentBatchTree.place?(tree, place) -> BatchPages.to_start(socket)
      draft == nil -> socket
      true -> assign(socket, draft: %{draft | photos: now.photos})
    end
  end

  def handle_event("validate", params, socket) do
    socket = BatchPages.drop_bad_photos(socket, [:photo, :retake])

    case params do
      %{"form" => params} -> {:noreply, validate(socket, params)}
      _photo -> {:noreply, socket}
    end
  end

  def handle_event("details", _params, socket),
    do: {:noreply, update(socket, :details?, &(!&1))}

  def handle_event("scan", %{"for" => field}, socket) do
    scanning = if field == "serial", do: :serial, else: :barcode
    {:noreply, assign(socket, scanning: scanning, scan_failed: false)}
  end

  def handle_event("stop-scan", _params, socket), do: {:noreply, assign(socket, scanning: nil)}

  def handle_event("scan_failed", _params, socket),
    do: {:noreply, assign(socket, scan_failed: true)}

  def handle_event("scanned", %{"code" => code}, socket),
    do: {:noreply, take_code(socket, socket.assigns.scanning || :barcode, code)}

  def handle_event("rescan", _params, socket),
    do: {:noreply, assign(socket, conflict: nil, scanning: :barcode, scan_failed: false)}

  def handle_event("cancel-conflict", _params, socket),
    do: {:noreply, assign(socket, conflict: nil, scanning: nil)}

  def handle_event("flag", _params, %{assigns: %{conflict: %{code: code}}} = socket),
    do: {:noreply, BatchPages.flag(socket, code)}

  def handle_event("retake", %{"photo" => id}, socket),
    do: {:noreply, assign(socket, retaking: if(id != "", do: id), photo_error: nil)}

  def handle_event("save", %{"form" => params} = submit, socket) do
    socket = validate(socket, params)

    case typed_conflict(socket.assigns, params["barcode"] || "") do
      nil -> {:noreply, save(socket, params, submit["then"])}
      conflict -> {:noreply, assign(socket, conflict: conflict, scanning: nil)}
    end
  end

  def handle_event("delete", _params, %{assigns: %{draft: %{id: id}}} = socket) do
    %{current_team: team, who: who, batch: batch} = socket.assigns

    case ChangeEquipmentBatch.delete(team, who, batch.id, id, DateTime.utc_now()) do
      {:ok, draft} ->
        {:noreply,
         socket
         |> put_flash(:info, "Deleted #{draft.title}.")
         |> push_navigate(to: after_delete(socket.assigns))}

      {:error, reason} ->
        {:noreply, BatchPages.refused(socket, reason)}
    end
  end

  defp validate(socket, params) do
    %{tree: tree, draft: draft, form_data: form} = socket.assigns
    changeset = form_changeset(tree, draft, form, params)
    socket |> assign(clashes: []) |> assign_form(Map.put(changeset, :action, :validate))
  end

  defp conflict(%{tree: tree, place: place, draft: draft}, code),
    do: EquipmentBatchScan.conflict(tree, place, code, draft)

  defp typed_conflict(assigns, code),
    do: if(String.trim(code) != "", do: conflict(assigns, code))

  # A serial number isn't a barcode: two makers can use one, so nothing is claimed.
  defp take_code(socket, :serial, code) do
    if EquipmentBatchScan.unreadable?(code),
      do: put_flash(socket, :error, unreadable_text()),
      else: socket |> put_code(:serial, String.trim(code)) |> assign(scanning: nil)
  end

  defp take_code(socket, :barcode, code) do
    case conflict(socket.assigns, code) do
      nil -> socket |> put_code(:barcode, String.trim(code)) |> assign(scanning: nil)
      %{kind: :unreadable} -> put_flash(socket, :error, unreadable_text())
      conflict -> assign(socket, conflict: conflict, scanning: nil)
    end
  end

  defp put_code(socket, field, code) do
    params = socket.assigns |> values() |> Map.put(to_string(field), code)
    validate(socket, params)
  end

  defp values(%{form: form, form_data: data}) do
    data
    |> Map.from_struct()
    |> Map.new(fn {field, value} -> {to_string(field), value && to_string(value)} end)
    |> Map.merge(form.params)
  end

  defp save(%{assigns: %{draft: nil}} = socket, params, next) do
    %{current_team: team, who: who, batch: batch, place: place} = socket.assigns
    opts = [photos: Enum.map(socket.assigns.photos, & &1.prepared), like: socket.assigns.like]
    now = DateTime.utc_now()

    case SaveEquipmentBatchItem.add_with_photos(team, who, batch.id, place, params, now, opts) do
      {:ok, draft} -> saved(socket, draft, next)
      {:error, reason} -> not_saved(socket, reason)
    end
  end

  defp save(%{assigns: %{draft: draft}} = socket, params, _next) do
    %{current_team: team, who: who, batch: batch, form_data: form} = socket.assigns
    now = DateTime.utc_now()

    case SaveEquipmentBatchItem.change(
           team,
           who,
           batch.id,
           draft.id,
           draft.version,
           form,
           params,
           now
         ) do
      {:ok, draft} ->
        socket
        |> put_flash(:info, "Saved #{draft.title}.")
        |> push_navigate(to: back_path(socket.assigns))

      {:error, :changed} ->
        changed_since(socket, params)

      {:error, reason} ->
        not_saved(socket, reason)
    end
  end

  defp saved(socket, draft, next) do
    %{current_team: team, tree: tree, place: place} = socket.assigns

    path =
      case next do
        "more" -> BatchPages.run_path(team, tree, place, draft.id)
        "return" -> BatchPages.place_path(team, tree, place)
        _open -> BatchPages.place_path(team, tree, {:draft, draft.id})
      end

    socket |> put_flash(:info, "Saved #{draft.title}.") |> push_navigate(to: path)
  end

  defp not_saved(socket, %Ecto.Changeset{} = changeset), do: assign_form(socket, changeset)
  defp not_saved(socket, reason), do: BatchPages.refused(socket, reason)

  defp changed_since(socket, params) do
    socket = BatchPages.reload(socket)
    %{tree: tree, draft: draft, form_data: opened} = socket.assigns

    case EquipmentBatchTree.draft(tree, draft.id) do
      nil ->
        BatchPages.to_start(socket)

      latest ->
        saved = EquipmentBatchItemFormViewModel.from_draft(latest)
        {params, clashes} = EquipmentBatchItemFormViewModel.merge(params, opened, saved)

        socket
        |> assign(draft: latest, form_data: saved)
        |> validate(params)
        |> assign(clashes: Enum.map(clashes, &clash(&1, tree)))
        |> put_flash(:error, ChangeEquipmentBatch.error_text(:changed))
    end
  end

  defp clash({field, value}, tree), do: {@labels[field], shown(field, value, tree)}

  defp shown(_field, "", _tree), do: "blank"

  defp shown("category", value, tree) do
    category =
      EquipmentBatchTree.category(tree, SaveEquipmentBatchItem.category_fields(tree, value))

    if category, do: category.title, else: "blank"
  end

  defp shown(_field, value, _tree), do: value

  defp progress(name, entry, socket) do
    if entry.done?,
      do: {:noreply, take_photo(socket, name, entry)},
      else: {:noreply, assign(socket, photo_error: nil)}
  end

  defp take_photo(socket, name, entry) do
    case BatchPages.take_photo(socket, entry) do
      {:ok, prepared} -> keep_photo(socket, name, prepared)
      {:error, text} -> assign(socket, photo_error: text)
    end
  end

  defp keep_photo(%{assigns: %{draft: nil}} = socket, :photo, prepared) do
    photo = %{id: "new-#{System.unique_integer([:positive])}", prepared: prepared}
    update(socket, :photos, &Enum.concat(&1, [photo]))
  end

  defp keep_photo(%{assigns: %{draft: nil, retaking: id}} = socket, :retake, prepared) do
    update(socket, :photos, fn photos ->
      Enum.map(photos, &if(&1.id == id, do: %{&1 | prepared: prepared}, else: &1))
    end)
  end

  defp keep_photo(socket, name, prepared) do
    case save_photo(socket.assigns, name, prepared, DateTime.utc_now()) do
      {:ok, _photo} -> socket |> BatchPages.reload() |> then(&changed(&1, &1.assigns.batch))
      {:error, reason} -> assign(socket, photo_error: ChangeEquipmentBatch.error_text(reason))
    end
  end

  defp save_photo(%{current_team: team, who: who, batch: batch} = assigns, :photo, prepared, now),
    do: SaveEquipmentBatchPhoto.add(team, who, batch.id, assigns.draft.id, prepared, now)

  defp save_photo(%{current_team: team, who: who, batch: batch} = assigns, :retake, prepared, now) do
    photo = Enum.find(assigns.draft.photos, &("#{&1.id}" == assigns.retaking))
    SaveEquipmentBatchPhoto.replace(team, who, batch.id, photo && photo.id, prepared, now)
  end

  defp back_path(%{back: "review", current_team: team, batch: batch}),
    do: BatchPages.review_path(team, batch)

  defp back_path(%{current_team: team, tree: tree, draft: %{id: id}}),
    do: BatchPages.place_path(team, tree, {:draft, id})

  defp back_path(%{current_team: team, tree: tree, place: place}),
    do: BatchPages.place_path(team, tree, place)

  defp after_delete(%{back: "review"} = assigns), do: back_path(assigns)

  defp after_delete(%{current_team: team, tree: tree, place: place}),
    do: BatchPages.place_path(team, tree, place)

  defp categories(tree) do
    own =
      for %{kind: :category, outcome: outcome} = setup <- tree.setups,
          outcome != :added,
          do: {setup.title, "new:#{setup.id}"}

    [
      {"Choose later", ""}
      | own ++ Enum.map(tree.kinds, &{&1.title, "kind:#{&1.d4h_kind_id}"})
    ]
  end

  # Only a supply is counted, and a category not chosen yet may be one.
  defp quantity?(%{form: form, tree: tree}) do
    category =
      EquipmentBatchTree.category(
        tree,
        SaveEquipmentBatchItem.category_fields(tree, form[:category].value)
      )

    category == nil or category.item_type == "supply" or
      to_string(form[:quantity].value) not in ["1", ""]
  end

  defp shown_photos(%{draft: nil, photos: photos}), do: photos
  defp shown_photos(%{draft: draft}), do: Enum.reject(draft.photos, &(&1.outcome == :added))

  defp inside?(tree, draft), do: EquipmentBatchTree.inside(tree, draft.id) != []

  def render(assigns) do
    assigns = assign(assigns, shown_photos: shown_photos(assigns))

    ~H"""
    <.code_conflict
      :if={@conflict}
      team={@current_team}
      tree={@tree}
      place={@place}
      conflict={@conflict}
    />
    <div class={@conflict && "hidden"}>
      <.batch_path team={@current_team} tree={@tree} place={@place} to />
      <h1 class="title">{@page_title}</h1>

      <.form for={@form} id="batch-item-form" phx-change="validate" phx-submit="save">
        <.error_summary form={@form} />
        <ul :if={@clashes != []} id="batch-item-clashes" class="text-danger-text mb-6">
          <li :for={{label, value} <- @clashes}>Someone else saved {label} as {value}.</li>
        </ul>

        <.code_field
          field={@form[:barcode]}
          label="Barcode (optional)"
          for={:barcode}
          scan="Scan a label"
          scanning={@scanning}
          scan_failed={@scan_failed}
        />

        <section :if={@camera?} id="batch-item-photos" class="mb-6">
          <h2 class="subheading">Item photo</h2>
          <ul class="flex flex-wrap gap-3 mb-2">
            <li :for={photo <- @shown_photos} id={"photo-#{photo.id}"}>
              <%= if @draft do %>
                <.batch_photo team={@current_team} photo={photo} of={@draft.title} size={:lg} />
              <% else %>
                <span class="batch-photo batch-photo-lg">
                  <img src={"data:image/jpeg;base64," <> photo.prepared.thumb} alt="The photo" />
                </span>
              <% end %>
              <label
                for={@uploads.retake.ref}
                id={"retake-#{photo.id}"}
                class="btn btn-sm mt-2"
                phx-click="retake"
                phx-value-photo={photo.id}
              >Retake</label>
            </li>
            <li
              :for={entry <- @uploads.photo.entries ++ @uploads.retake.entries}
              id={"uploading-#{entry.ref}"}
            >
              <.busy_photo entry={entry} class="batch-photo batch-photo-lg" />
            </li>
            <li>
              <label
                for={@uploads.photo.ref}
                id="add-photo"
                class="btn"
                phx-click="retake"
                phx-value-photo=""
              >Add photo</label>
            </li>
          </ul>
          <div :if={@photo_error} id="photo-error" role="alert" class="field-error mb-2">
            <.error>{@photo_error}</.error>
            <label
              for={if @retaking, do: @uploads.retake.ref, else: @uploads.photo.ref}
              class="btn btn-sm"
            >Try again</label>
          </div>
          <.live_file_input upload={@uploads.photo} class="sr-only" />
          <.live_file_input upload={@uploads.retake} class="sr-only" />
          <p class="hint mt-2">The first photo is the item's picture in {@service}.</p>
        </section>

        <.input field={@form[:title]} label="Name" autocomplete="off" />
        <.input
          field={@form[:category]}
          type="select"
          label="Category"
          options={categories(@tree)}
        />
        <.input
          :if={quantity?(assigns)}
          field={@form[:quantity]}
          label="Quantity"
          inputmode="numeric"
          autocomplete="off"
        >
          More than 1 is for supplies, such as batteries. They're 1 item with a count.
        </.input>
        <.code_field
          field={@form[:serial]}
          label="Serial number (optional)"
          for={:serial}
          scan="Scan the serial number"
          scanning={@scanning}
          scan_failed={@scan_failed}
        />

        <p class="mb-4">
          <.a
            id="batch-item-details"
            href="#"
            phx-click="details"
            aria-expanded={to_string(@details?)}
          >Brand, model, expiry and notes</.a>
        </p>
        <div id="batch-item-more" class={!@details? && "hidden"}>
          <.input
            field={@form[:brand]}
            type="combobox"
            label="Brand (optional)"
            options={EquipmentItemFormViewModel.brands(@items)}
            free_text
          />
          <.input
            field={@form[:model]}
            type="combobox"
            label="Model (optional)"
            options={EquipmentItemFormViewModel.models(@items, @form[:brand].value)}
            free_text
          />
          <.input field={@form[:expires_on]} type="date" label="Expires (optional)" />
          <.input field={@form[:notes]} type="textarea" label="Notes (optional)" />
        </div>

        <.form_actions :if={!@draft}>
          <.button
            id="save-open"
            name="then"
            value="open"
            variant={:success}
            phx-disable-with="Saving…"
          >Save and open</.button>
          <.button id="save-item" name="then" value="return" phx-disable-with="Saving…">Save item</.button>
          <.button id="save-more" name="then" value="more" phx-disable-with="Saving…">Save and scan more</.button>
          <.button id="batch-item-cancel" navigate={back_path(assigns)}>Cancel</.button>
        </.form_actions>
        <p :if={!@draft} class="hint">Save and open lets you add what is inside.</p>
        <.form_actions :if={@draft}>
          <.button id="save-item" variant={:success} phx-disable-with="Saving…">Save item</.button>
          <.button id="batch-item-cancel" navigate={back_path(assigns)}>Cancel</.button>
          <.button
            :if={!inside?(@tree, @draft)}
            id="batch-item-delete"
            type="button"
            phx-click="delete"
            data-confirm={"Delete #{@draft.title}? It comes out of this batch."}
            data-confirm-button="Delete item"
            data-confirm-danger
          >
            Delete item
          </.button>
        </.form_actions>
        <p :if={@draft && inside?(@tree, @draft)} id="batch-item-has-items" class="hint">
          {ChangeEquipmentBatch.has_items_text(@draft)}
        </p>
      </.form>
    </div>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true
  attr :label, :string, required: true
  attr :for, :atom, required: true, values: [:barcode, :serial]
  attr :scan, :string, required: true
  attr :scanning, :atom, required: true, doc: "the field the camera reads for, or nil"
  attr :scan_failed, :boolean, required: true

  # The camera opens under the box it fills, which takes the code typed too.
  defp code_field(assigns) do
    ~H"""
    <div class="flex items-end gap-2">
      <.input field={@field} label={@label} autocomplete="off" field_class="flex-1 min-w-0" />
      <.button
        id={"scan-#{@for}"}
        type="button"
        icon="scan-line"
        class="mb-6"
        phx-click={if @scanning == @for, do: "stop-scan", else: "scan"}
        phx-value-for={@for}
        aria-label={if @scanning == @for, do: "Stop scanning", else: @scan}
      >
        {if @scanning == @for, do: "Stop", else: "Scan"}
      </.button>
    </div>
    <div :if={@scanning == @for} class="mb-6">
      <.qr_scanner
        id={"form-scanner-#{@for}"}
        label={@scan}
        reader={:barcode}
        variant={:secondary}
        stop={false}
        data-autostart
      />
      <p :if={@scan_failed} id="scan-failed" class="text-danger-text mt-2">
        The camera did not start. Allow camera access, or type the code.
      </p>
    </div>
    """
  end
end
