defmodule Web.FileFormLive do
  use Web,
      {:live_view_app_layout,
       access: :team, view_events: ["validate", "remove"], member_events: ["save"]}

  import Web.Components.Files, only: [tab_path: 2, on: 1]

  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
  alias App.Operation.AddFiles
  alias Service.Format
  alias Web.ActivityLive
  alias Web.Components.Messages
  alias Web.Components.Reply

  # Add files (#1184): photos and PDFs, on an activity at
  # /teams/:subdomain/activities/:id/files/new (:activity), or on an equipment item at
  # /teams/:subdomain/equipment/:id/files/new (:item). It opens only for whoever may add
  # now (AddFiles.may_add?/4): on an activity a member who attended or a team admin, on
  # an item a team admin. Anyone else gets a 404. Add files and Cancel go back to the
  # record's Files tab.
  #
  # On an item with a model, the page first asks who the files are for: the item, to
  # start, or every item of its model, as for a manual (Part 3).
  #
  # The files on the left and Before you add in a panel beside them; on a phone the
  # panel comes first. A computer gets a box that takes files dropped on it, and a phone
  # Take a photo, which opens its camera, and Select files. Each file uploads the moment
  # it is picked and is checked on arrival (Service.RecordFile.check/1), so one SAR Duty
  # cannot keep is refused at once, by name, and the rest go on.
  #
  # A team admin's check box sets Team admins only on every file of the send; a member's
  # files are for every member. Add reads each file, which can take a while for 20, so it
  # runs beside the page and says Adding… until it lands on the Files tab. It runs under
  # App.TaskSupervisor, not the page, so leaving the page never stops it halfway.
  def mount(%{"id" => id}, _session, socket) do
    %{current_team: team, team_admin?: team_admin?, current_user: user} = socket.assigns
    record = record(socket.assigns.live_action, team, id)
    now = DateTime.utc_now()
    # Who adds: the member logged in, or a team admin's own member row when they have one.
    who = %{user: user, team_admin?: team_admin?, member: Reply.replier(socket.assigns, now)}
    if !AddFiles.may_add?(team, record, who, now), do: raise(Web.Status.NotFound)

    socket =
      socket
      |> assign(
        page_title: "#{record.title} · Add files",
        team: team,
        record: record,
        model: model(record),
        for: "item",
        who: who,
        admins_only?: false,
        error: nil,
        refused: [],
        adding: nil,
        adding_ref: nil
      )
      |> allow_upload(:files,
        # Any file, so one that isn't a photo or a PDF is named and refused by its
        # contents (Service.RecordFile.check/1), not left out by the picker.
        accept: :any,
        max_entries: Service.RecordFile.max_files(),
        max_file_size: Service.RecordFile.max_bytes(),
        auto_upload: true,
        progress: &handle_progress/3
      )

    {:ok, socket}
  end

  defp record(:activity, team, id), do: ActivityLive.fetch_activity(team, id)
  defp record(:item, team, id), do: EquipmentItem.find!(team, id)

  defp model(%EquipmentItem{} = item) do
    case EquipmentModel.for_item(item) do
      nil -> nil
      model -> %{model: model, items: EquipmentModel.item_titles(model)}
    end
  end

  defp model(_activity), do: nil

  defp handle_progress(:files, %{done?: true} = entry, socket) do
    checked =
      consume_uploaded_entry(socket, entry, fn %{path: path} ->
        {:postpone, path |> File.read!() |> Service.RecordFile.check()}
      end)

    case checked do
      :ok ->
        {:noreply, socket}

      {:error, text} ->
        {:noreply,
         socket
         |> cancel_upload(:files, entry.ref)
         |> refused("#{entry.client_name}: #{text}")}
    end
  end

  defp handle_progress(:files, _entry, socket), do: {:noreply, socket}

  def handle_event("validate", params, socket) do
    socket = if params["_target"] == ["files"], do: assign(socket, refused: []), else: socket

    {:noreply,
     socket
     |> assign(error: nil, admins_only?: params["admins_only"] == "true")
     |> assign_for(params)
     |> refuse_uploads()}
  end

  def handle_event("remove", %{"ref" => ref}, socket) do
    known? = Enum.any?(socket.assigns.uploads.files.entries, &(&1.ref == ref))
    {:noreply, if(known?, do: cancel_upload(socket, :files, ref), else: socket)}
  end

  def handle_event("save", _params, %{assigns: %{adding: count}} = socket) when is_integer(count),
    do: {:noreply, socket}

  def handle_event("save", params, socket) do
    socket =
      socket
      |> assign(error: nil, admins_only?: params["admins_only"] == "true")
      |> assign_for(params)
      |> refuse_uploads()

    entries = socket.assigns.uploads.files.entries

    cond do
      entries == [] ->
        {:noreply, assign(socket, error: :none)}

      Enum.any?(entries, &(!&1.done? or &1.cancelled?)) ->
        {:noreply,
         put_flash(socket, :error, "The files are still uploading. Add them once they finish.")}

      true ->
        {:noreply, add(socket)}
    end
  end

  defp assign_for(socket, params),
    do: assign(socket, for: if(params["for"] == "model", do: "model", else: "item"))

  # The uploads move to a folder of this send's own, and the files are read beside the
  # page. The folder goes when the reading ends, whatever it did.
  defp add(socket) do
    %{team: team, who: who, admins_only?: admins_only?} = socket.assigns
    target = target(socket.assigns)
    dir = Path.join(System.tmp_dir!(), "sarduty-add-files-#{Ecto.UUID.generate()}")
    File.mkdir_p!(dir)

    files =
      consume_uploaded_entries(socket, :files, fn %{path: path}, entry ->
        kept = Path.join(dir, entry.uuid)
        # The same disk moves it; another disk copies it.
        with {:error, _reason} <- File.rename(path, kept), do: File.cp!(path, kept)
        {:ok, %{path: kept, name: entry.client_name}}
      end)

    task =
      Task.Supervisor.async_nolink(App.TaskSupervisor, fn ->
        try do
          AddFiles.call(team, target, who, files, admins_only?, DateTime.utc_now())
        after
          File.rm_rf(dir)
        end
      end)

    assign(socket, adding: length(files), adding_ref: task.ref)
  end

  # A forged "model" on an item with none is refused by AddFiles (:no_model).
  defp target(%{record: %EquipmentItem{} = item, for: "model"}), do: {item, :model}
  defp target(%{record: %EquipmentItem{} = item}), do: {item, :item}
  defp target(%{record: activity}), do: activity

  # cspell:ignore demonitor -- Process.demonitor/2, Elixir's
  def handle_info({ref, result}, %{assigns: %{adding_ref: ref}} = socket) do
    Process.demonitor(ref, [:flush])
    {:noreply, landed(result, socket)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{assigns: %{adding_ref: ref}} = socket) do
    {:noreply,
     socket
     |> assign(adding: nil, adding_ref: nil)
     |> put_flash(:error, "The files did not save. Add them again.")}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp landed({:ok, %{added: added} = result}, socket) when added > 0 do
    %{team: team, record: record} = socket.assigns
    {kind, text} = AddFiles.result_text(result)

    socket
    |> put_flash(kind, text)
    |> push_navigate(to: tab_path(team, on(record)))
  end

  defp landed({:ok, result}, socket) do
    {kind, text} = AddFiles.result_text(result)
    socket |> assign(adding: nil, adding_ref: nil) |> put_flash(kind, text)
  end

  defp landed({:error, reason}, socket) do
    socket
    |> assign(adding: nil, adding_ref: nil)
    |> put_flash(:error, AddFiles.error_text(reason))
  end

  # So what is listed is what Add sends.
  defp refuse_uploads(socket) do
    upload = socket.assigns.uploads.files

    socket = upload |> invalid() |> Enum.reduce(socket, &refuse(&2, upload, &1))
    over = socket.assigns.uploads.files |> picked() |> Enum.drop(upload.max_entries)

    if over == [] do
      socket
    else
      over
      |> Enum.reduce(socket, &cancel_upload(&2, :files, &1.ref))
      |> refused("#{AddFiles.error_text(:too_many)} The rest were left out.")
    end
  end

  # Every file refused since the last pick, so one refusal never hides another.
  defp refused(socket, text) do
    refused = [text | socket.assigns.refused]

    socket
    |> assign(refused: refused)
    |> put_flash(:error, refused |> Enum.reverse() |> Enum.join(" "))
  end

  defp invalid(upload), do: Enum.reject(upload.entries, & &1.valid?)

  # The files still picked: one that was removed stays with the upload for a moment.
  defp picked(upload), do: Enum.reject(upload.entries, & &1.cancelled?)

  defp refuse(socket, upload, entry) do
    text =
      case upload_errors(upload, entry) do
        [:too_large | _rest] ->
          "Select files under #{Format.file_size(upload.max_file_size)} each."

        [:too_many_files | _rest] ->
          AddFiles.error_text(:too_many)

        _other ->
          "That file did not upload. Try again."
      end

    socket
    |> cancel_upload(:files, entry.ref)
    |> refused("#{entry.client_name}: #{text}")
  end

  defp photo?(entry), do: String.starts_with?(entry.client_type || "", "image/")

  def render(assigns) do
    assigns =
      assign(assigns,
        entries: picked(assigns.uploads.files),
        back: tab_path(assigns.team, on(assigns.record))
      )

    ~H"""
    <.crumbs team={@team} record={@record} />
    <h1 class="title">Add files</h1>
    <p id="files-lead" class="lead">
      For {for_text(@record, @team)}. The team sees them as soon as you add them.
    </p>

    <form id="files-form" phx-change="validate" phx-submit="save">
      <div class="cert-layout">
        <div class="cert-layout-file">
          <.input
            :if={@model}
            type="radios"
            id="files-for"
            name="for"
            label="These files are for"
            value={@for}
            options={[
              {@record.title, "item",
               "This item only, such as its programming sheet or a photo of damage."},
              {"Every #{model_name(@record, @model.model)}", "model", model_hint(@model.items)}
            ]}
          />
          <div
            id="files-pick"
            phx-hook="PhotoPick"
            phx-drop-target={@adding == nil && @uploads.files.ref}
            class={["mb-6", @error == :none && "field-error"]}
          >
            <span id="files-label" class="label block mb-1">Files</span>
            <.error :if={@error == :none} id="files-error">
              {AddFiles.error_text(:none)}
            </.error>
            <div id="files-drop" class="photo-drop is-many">
              <div class="photo-drop-body">
                <span class="photo-drop-text">Drop photos and PDFs here.</span>
                <div class="flex flex-wrap gap-2">
                  <%!-- The camera on the back of the phone: the photo is of the record. --%>
                  <.button
                    id="files-take"
                    type="button"
                    class="file-take"
                    disabled={@adding != nil}
                    data-photo-pick="camera"
                    data-photo-capture="environment"
                  >
                    Take a photo
                  </.button>
                  <.button
                    id="files-select"
                    type="button"
                    disabled={@adding != nil}
                    data-photo-pick="file"
                  >
                    Select files
                  </.button>
                </div>
              </div>
            </div>
            <p class="hint mt-2">
              Up to {Service.RecordFile.max_files()} at a time, {Format.file_size(
                Service.RecordFile.max_bytes()
              )} each.
            </p>
            <.live_file_input upload={@uploads.files} class="hidden" aria-labelledby="files-label" />

            <ul :if={@entries != []} id="files-picked" class="file-picked">
              <li :for={entry <- @entries} id={"files-entry-#{entry.ref}"}>
                <%!-- A phone's own preview. A browser that cannot draw the file leaves the thumb plain. --%>
                <span :if={photo?(entry)} class="file-picked-thumb">
                  <.busy_photo :if={!entry.done?} entry={entry} size={:thumb} />
                  <.live_img_preview :if={entry.done?} entry={entry} alt="" data-hide-on-error />
                </span>
                <span :if={!photo?(entry)} class="file-picked-thumb is-plain">
                  <.icon name="file" />
                </span>
                <strong class="block">{entry.client_name}</strong>
                <span class="hint block">
                  {Format.file_size(entry.client_size)}{if !entry.done?, do: " · Uploading"}
                </span>
                <.a
                  id={"files-remove-#{entry.ref}"}
                  href="#"
                  phx-click="remove"
                  phx-value-ref={entry.ref}
                >Remove</.a>
              </li>
            </ul>
            <.spinner :if={@adding} id="files-adding" class="block mt-4">
              {Format.count(@adding, one: "Adding %d file…", many: "Adding %d files…")}
            </.spinner>
          </div>
          <.form_actions class="mt-6">
            <.button
              id="files-save"
              variant={:success}
              disabled={@adding != nil}
              phx-disable-with="Adding…"
            >
              {save_text(@adding, length(@entries))}
            </.button>
            <.button id="files-cancel" navigate={@back}>Cancel</.button>
          </.form_actions>
        </div>
        <aside class="cert-layout-panel photo-guide-first">
          <h2 class="subheading">Before you add</h2>
          <ul id="files-rules" class="file-rules">
            <li>Everyone on {@team.name} sees these files.</li>
            <li :if={@who.team_admin? and !item?(@record)}>
              Nothing that shows or names someone the team came to help, unless only team admins see it.
            </li>
            <li :if={!@who.team_admin? and !item?(@record)}>
              Nothing that shows or names someone the team came to help.
            </li>
            <li :if={!item?(@record)}>Ask a member before you add a close-up of them.</li>
          </ul>
          <.input
            :if={@who.team_admin?}
            type="checkbox"
            id="files-admins-only"
            name="admins_only"
            label="Only team admins see these"
            checked={@admins_only?}
          >
            {if item?(@record),
              do: "For an invoice or a warranty, say.",
              else: "For anything that shows or names someone the team came to help."}
          </.input>
        </aside>
      </div>
    </form>
    """
  end

  attr :team, :any, required: true
  attr :record, :any, required: true

  defp crumbs(%{record: %EquipmentItem{}} = assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={~p"/teams/#{@team}/equipment"} />
      <:item label={@record.title} path={~p"/teams/#{@team}/equipment/#{@record.id}"} />
      <:item label="Add files" />
    </.breadcrumbs>
    """
  end

  defp crumbs(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Activities" path={~p"/teams/#{@team}/activities"} />
      <:item label={@record.ref_id} path={~p"/teams/#{@team}/activities/#{@record.id}"} />
      <:item label="Add files" />
    </.breadcrumbs>
    """
  end

  defp item?(record), do: match?(%EquipmentItem{}, record)

  defp for_text(%EquipmentItem{title: title}, _team), do: title

  defp for_text(activity, team),
    do: "#{activity.title}, #{Format.date_short(activity.started_at, team.timezone)}"

  # The brand and model, as the item names them: "Motorola APX 900".
  defp model_name(%EquipmentItem{brand: brand}, model) when is_binary(brand),
    do: "#{brand} #{model.title}"

  defp model_name(_item, model), do: model.title

  # Names the items, or counts them past a few, as Messages.names_or_count/2 does.
  defp model_hint(items) do
    counted = items |> length() |> Format.count(one: "%d item", many: "%d items")

    if Messages.name_them?(items),
      do: "#{counted}: #{Format.and_list(items)}. For a manual.",
      else: "#{counted}. For a manual."
  end

  defp save_text(adding, _picked) when is_integer(adding), do: "Adding…"
  defp save_text(nil, 0), do: "Add files"
  defp save_text(nil, picked), do: Format.count(picked, one: "Add %d file", many: "Add %d files")
end
