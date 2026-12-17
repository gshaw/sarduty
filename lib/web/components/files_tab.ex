defmodule Web.Components.FilesTab do
  @moduledoc """
  A record's Files tab (#1184), on an activity or an equipment item, and Files on an
  equipment model's page: Add files, then Sort by (Grid only), Access (team admins), and
  Grid or List, then the files. Every choice rides in the address, and the menus send
  `files-choices` to the page.

  Add files adds in place (/styles/file-drop#list): it opens the file picker, and files
  dropped anywhere on the page, or pasted on it, are added the same way. Each shows
  in the grid as it uploads, with Cancel, and is checked the moment it's up
  (Service.RecordFile.check/1), so one SAR Duty can't keep is refused at once, by name,
  and the rest go on. Beside the button, a team admin's check box sets Team admins only
  on what they add next, and on an item with a model a choice says who the files are for
  (Part 3). A file goes in with both as they were when it was picked, whatever changes
  while it comes. The team sees each once it passes the virus check (Part 2).

  List view deletes many at once (/styles/action-bar); Grid has no check boxes. The
  confirm opens from the server and deletes the files it names, whatever is checked since.

  Each file goes in the moment it's up, under App.TaskSupervisor, not the page, so
  leaving the page never loses one, and after the one before it, so 20 photos never
  decode at once on a small server. Its events skip the team pages' hook (#440), so it
  refuses a team admin viewing as a member itself. It sends `{:files_flash, kind, text}`
  to the page for a flash, and `:files_added` once a file is in, so the page loads its
  files again.

  Assigns: `team`, `record` (an Activity, an EquipmentItem, or an EquipmentModel), `model`
  (the item's EquipmentModel, or nil), `model_items` (on a model's page,
  `{"Philips HeartStart", 4}`, the items that lose a file it deletes), `who` (`%{user:, member:, team_admin?:}`, for AddFiles),
  `viewing_as`, `may_add?` (AddFiles.may_add?/3), `noun` (the record, for No files yet),
  and the files: `files` (every one the viewer sees, and their own being checked),
  `shown` (what the choices leave, in order), `options` (FilesTab.options/2's),
  `added_by`, and `for` (on an item, file_list/1's).
  """
  use Web, :live_component

  import Web.Components.ActionBar, only: [action_bar: 1]
  import Web.Components.FileDrop, only: [list_drop: 1]
  import Web.Components.Files
  import Web.Components.FilterBar, only: [filter_menu: 1]
  import Web.Components.GridOrList
  import Web.Components.Table, only: [row_count: 1]

  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
  alias App.Model.Member
  alias App.Operation.AddFiles
  alias App.Operation.DeleteFile
  alias App.ViewData.FilesTab
  alias Service.Format
  alias Web.UserAuth

  def update(%{added: {ref, result}}, socket) do
    entry = Enum.find(socket.assigns.uploads.files.entries, &(&1.ref == ref))
    send(self(), :files_added)
    {:ok, socket |> added(entry) |> say(entry, result)}
  end

  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(assigns)
     |> assign_new(:admins_only?, fn -> false end)
     |> assign_new(:for, fn -> "item" end)
     |> assign_new(:adding, fn -> MapSet.new() end)
     |> assign_new(:picked_with, fn -> %{} end)
     |> assign_new(:last, fn -> nil end)
     |> assign_new(:refused, fn -> [] end)
     |> assign_new(:checked, fn -> MapSet.new() end)
     |> assign_new(:confirming, fn -> nil end)
     |> assign_new(:model, fn -> nil end)
     |> assign_new(:viewing_as, fn -> nil end)
     |> assign_new(:model_titles, fn ->
       assigns[:model] && EquipmentModel.item_titles(assigns.model)
     end)
     |> allow_files()}
  end

  defp allow_files(socket) do
    if socket.assigns.may_add? and !uploads?(socket.assigns) do
      allow_upload(socket, :files,
        accept: :any,
        max_entries: Service.RecordFile.max_files(),
        max_file_size: Service.RecordFile.max_bytes(),
        auto_upload: true,
        progress: &handle_progress/3
      )
    else
      socket
    end
  end

  defp uploads?(assigns), do: match?(%{uploads: %{files: _}}, assigns)

  defp handle_progress(
         :files,
         %{done?: true} = entry,
         %{assigns: %{viewing_as: %Member{}}} = socket
       ) do
    member = socket.assigns.viewing_as

    {:noreply,
     socket
     |> cancel_upload(:files, entry.ref)
     |> flash(:error, UserAuth.view_as_refusal(member))}
  end

  defp handle_progress(:files, %{done?: true} = entry, socket) do
    checked =
      consume_uploaded_entry(socket, entry, fn %{path: path} ->
        {:postpone, path |> File.read!() |> Service.RecordFile.check()}
      end)

    case checked do
      :ok ->
        {:noreply, start_adding(socket, entry)}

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

    choices = %{
      admins_only?: params["admins_only"] == "true",
      for: if(params["for"] == "model", do: "model", else: "item")
    }

    {:noreply, socket |> assign(choices) |> picked_with(choices) |> refuse_uploads()}
  end

  def handle_event("cancel", %{"ref" => ref}, socket) do
    %{assigns: %{uploads: %{files: upload}, adding: adding}} = socket
    known? = Enum.any?(upload.entries, &(&1.ref == ref)) and not MapSet.member?(adding, ref)

    if known?,
      do: {:noreply, cancel_upload(socket, :files, ref)},
      else: {:noreply, socket}
  end

  def handle_event("check", params, socket),
    do: {:noreply, assign(socket, checked: params |> file_ids() |> MapSet.new())}

  def handle_event("confirm_delete", _params, socket) do
    %{shown: shown, checked: checked} = socket.assigns

    case Enum.filter(shown, &MapSet.member?(checked, &1.id)) do
      [] -> {:noreply, socket}
      confirming -> {:noreply, assign(socket, confirming: confirming)}
    end
  end

  def handle_event("cancel_delete", _params, socket),
    do: {:noreply, assign(socket, confirming: nil)}

  def handle_event("delete_checked", _params, %{assigns: %{viewing_as: %Member{}}} = socket) do
    text = UserAuth.view_as_refusal(socket.assigns.viewing_as)
    {:noreply, socket |> assign(confirming: nil) |> flash(:error, text)}
  end

  def handle_event("delete_checked", _params, %{assigns: %{confirming: [_ | _]}} = socket) do
    %{team: team, confirming: confirming, who: who} = socket.assigns
    result = DeleteFile.call_each(team, confirming, who)
    kind = if result.refused == [], do: :info, else: :error
    send(self(), :files_added)

    {:noreply,
     socket
     |> assign(checked: MapSet.new(), confirming: nil)
     |> flash(kind, DeleteFile.result_text(result))}
  end

  def handle_event("delete_checked", _params, socket), do: {:noreply, socket}

  defp file_ids(params) do
    params
    |> Map.get("file_ids", [])
    |> List.wrap()
    |> Enum.flat_map(fn id ->
      case Integer.parse(id) do
        {id, ""} -> [id]
        _other -> []
      end
    end)
  end

  # The browser sends the form as files are picked, so a new file takes its choices.
  defp picked_with(socket, choices) do
    %{uploads: %{files: upload}, picked_with: picked_with} = socket.assigns

    assign(socket,
      picked_with: Map.new(upload.entries, &{&1.ref, picked_with[&1.ref] || choices})
    )
  end

  defp start_adding(socket, entry) do
    %{team: team, record: record, who: who, id: id, last: last} = socket.assigns

    %{admins_only?: admins_only?, for: for} =
      socket.assigns.picked_with[entry.ref] || Map.take(socket.assigns, [:admins_only?, :for])

    target = target(record, for)
    file = stage(socket, entry)
    page = self()

    {:ok, pid} =
      Task.Supervisor.start_child(App.TaskSupervisor, fn ->
        wait_for(last)

        add(page, id, entry.ref, file.path, fn ->
          AddFiles.call(team, target, who, [file], admins_only?)
        end)
      end)

    assign(socket, last: pid, adding: MapSet.put(socket.assigns.adding, entry.ref))
  end

  # A forged "model" on an item with none is refused by AddFiles (:no_model).
  defp target(%EquipmentItem{} = item, "model"), do: {item, :model}
  defp target(%EquipmentItem{} = item, _for), do: {item, :item}
  defp target(record, _for), do: record

  # The upload moves to a file of its own, which goes when the reading ends, whatever it
  # did. The same disk moves it; another disk copies it.
  defp stage(socket, entry) do
    path = consume_uploaded_entry(socket, entry, fn %{path: path} -> {:postpone, path} end)
    kept = Path.join(System.tmp_dir!(), "sarduty-add-files-#{Ecto.UUID.generate()}")
    with {:error, _reason} <- File.rename(path, kept), do: File.cp!(path, kept)
    %{path: kept, name: entry.client_name}
  end

  defp wait_for(nil), do: :ok

  defp wait_for(pid) do
    ref = Process.monitor(pid)

    receive do
      {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
    end
  end

  # The page hears how it went, a crash too, which still reaches the log.
  defp add(page, id, ref, path, call) do
    send_update(page, __MODULE__, id: id, added: {ref, call.()})
  catch
    kind, reason ->
      send_update(page, __MODULE__, id: id, added: {ref, :failed})
      :erlang.raise(kind, reason, __STACKTRACE__)
  after
    File.rm(path)
  end

  # The file's upload is done with, and goes once its channel closes.
  defp added(socket, entry) do
    consume_uploaded_entry(socket, entry, fn _meta -> {:ok, nil} end)
    update(socket, :adding, &MapSet.delete(&1, entry.ref))
  end

  # The files show in the grid as they land, so only what was left out is said.
  defp say(socket, _entry, {:ok, result}) do
    case AddFiles.left_out_text(result) do
      nil -> socket
      text -> refused(socket, text)
    end
  end

  defp say(socket, _entry, {:error, reason}),
    do: flash(socket, :error, AddFiles.error_text(reason))

  defp say(socket, entry, :failed),
    do: refused(socket, AddFiles.left_out_text(%{unread: [], unsaved: [entry.client_name]}))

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

  defp invalid(upload), do: Enum.reject(upload.entries, & &1.valid?)

  # The files still picked: one that was cancelled stays with the upload for a moment.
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

  # Every file refused since the last pick, so one refusal never hides another.
  defp refused(socket, text) do
    refused = [text | socket.assigns.refused]

    socket
    |> assign(refused: refused)
    |> flash(:error, refused |> Enum.reverse() |> Enum.join(" "))
  end

  defp flash(socket, kind, text) do
    send(self(), {:files_flash, kind, text})
    socket
  end

  def render(assigns) do
    %{team: team, record: record, options: options} = assigns
    on = on(record)
    upload = if assigns.may_add? and uploads?(assigns), do: assigns.uploads.files
    checkable = checkable(assigns)
    checked = if checkable, do: MapSet.intersection(assigns.checked, checkable)

    assigns =
      assign(assigns,
        on: on,
        checkable: checkable,
        checked_files: Enum.filter(assigns.shown, &(checked && MapSet.member?(checked, &1.id))),
        upload: upload,
        entries: if(upload, do: picked(upload), else: []),
        path: fn changes -> tab_path(team, on, FilesTab.query(options, changes)) end,
        form:
          to_form(%{"sort" => FilesTab.shown_sort(options), "access" => options.access || ""},
            as: :files
          )
      )

    ~H"""
    <div>
      <.list_drop id={@id} upload={@upload}>
        <form
          :if={@upload}
          id="files-add-form"
          phx-change="validate"
          phx-submit="validate"
          phx-target={@myself}
        >
          <.add_files
            id="files"
            upload={@upload}
            team_admin?={@who.team_admin?}
            admins_only?={@admins_only?}
            on={@on |> elem(0)}
          >
            <div :if={@model} class="files-for">
              <.input
                type="radios"
                id="files-for"
                name="for"
                label="These files are for"
                value={@for}
                options={[
                  {@record.title, "item",
                   "This item only, such as its programming sheet or a photo of damage."},
                  {"Every #{model_name(@record, @model)}", "model", model_hint(@model_titles)}
                ]}
              />
            </div>
          </.add_files>
          <.live_file_input upload={@upload} class="hidden" aria-labelledby="files-add" />
        </form>
        <div class="files-bar">
          <.form
            for={@form}
            id="files-choices"
            class="files-bar-menus"
            phx-change="files-choices"
            phx-submit="files-choices"
          >
            <.filter_menu
              :if={@options.view == :grid}
              id="files-sort"
              name="files[sort]"
              label="Sort by"
              options={FilesTab.grid_sorts()}
              value={@form[:sort].value}
              on={@form[:sort].value != "added-"}
            />
            <.filter_menu
              :if={@who.team_admin?}
              id="files-access"
              name="files[access]"
              label="Access"
              options={[{"All", ""}, {"Every member", "members"}, {"Team admins only", "admins"}]}
              value={@form[:access].value}
              on={@options.access != nil}
            />
          </.form>
          <.grid_or_list
            id="files-view"
            grid={@path.(view: :grid)}
            list={@path.(view: :list)}
            current={@options.view}
          />
        </div>
        <.empty_state :if={@files == [] and @entries == []} id="files-none" title="No files yet">
          <span :if={@upload} class="drop-words">
            Drop photos and documents here, or use Add files.
          </span>
          <span class={@upload && "no-drop-words"}>
            Photos and documents added to this {@noun} show here.
          </span>
        </.empty_state>
        <.empty_state :if={@files != [] and @shown == []} id="files-no-match" title="No files match">
          Select All under Access to see every file.
        </.empty_state>
        <ul
          :if={@entries != [] and @options.view == :list}
          id="files-uploading"
          class="file-grid mb-4"
        >
          <.upload_tile
            :for={entry <- @entries}
            id={"files-upload-#{entry.ref}"}
            entry={entry}
            adding={entry.done?}
            target={@myself}
          />
        </ul>
        <.row_count id="files-count" count={length(@shown)} noun="files" />
        <.file_grid
          :if={(@shown != [] or @entries != []) and @options.view == :grid}
          id="files-grid"
          files={@shown}
          team={@team}
          on={@on}
        >
          <:uploading>
            <.upload_tile
              :for={entry <- @entries}
              id={"files-upload-#{entry.ref}"}
              entry={entry}
              adding={entry.done?}
              target={@myself}
            />
          </:uploading>
        </.file_grid>
        <.form
          :if={@shown != [] and @options.view == :list}
          for={%{}}
          id="files-list-form"
          phx-change="check"
          phx-submit="confirm_delete"
          phx-target={@myself}
        >
          <.file_list
            id="files-list"
            files={@shown}
            team={@team}
            on={@on}
            added_by={@added_by}
            for={@for_labels}
            sort={@options.sort}
            path_fn={fn changes -> @path.(Keyword.take(changes, [:sort])) end}
            checkable={@checkable}
            checked={MapSet.new(@checked_files, & &1.id)}
          />
          <.action_bar
            :if={@checkable}
            id="files-bar"
            hint={if @checked_files == [], do: "Check files, then delete them together."}
          >
            <.button
              id="files-delete-checked"
              variant={:danger}
              disabled={@checked_files == []}
            >
              {delete_text(length(@checked_files))}
            </.button>
          </.action_bar>
        </.form>
        <.delete_dialog
          :if={@confirming}
          files={@confirming}
          model={losing_model(assigns)}
          myself={@myself}
        />
      </.list_drop>
    </div>
    """
  end

  defp checkable(%{options: %{view: :list}, shown: shown, who: who}) do
    ids = for file <- shown, DeleteFile.may?(file, who), into: MapSet.new(), do: file.id
    if MapSet.size(ids) > 0, do: ids
  end

  defp checkable(_assigns), do: nil

  attr :files, :list, required: true
  attr :model, :string, default: nil
  attr :myself, :any, required: true

  # Its id names the files, so the next confirm opens a new dialog.
  defp delete_dialog(assigns) do
    assigns = assign(assigns, confirm: Web.DeleteConfirm.files(assigns.files, assigns.model))

    ~H"""
    <.confirm_dialog
      id={"files-delete-dialog-#{:erlang.phash2(Enum.map(@files, & &1.id))}"}
      phx-hook="AskDialog"
      phx-target={@myself}
      phx-mounted={JS.ignore_attributes(["open"])}
      data-confirm-event="delete_checked"
      data-cancel-event="cancel_delete"
      question={@confirm["data-confirm"]}
      warning={@confirm["data-confirm-warning"]}
      check={@confirm["data-confirm-check"]}
      action={@confirm["data-confirm-button"]}
      variant={:danger}
    />
    """
  end

  defp delete_text(0), do: "Delete files"
  defp delete_text(count), do: Format.count(count, one: "Delete %d file", many: "Delete %d files")

  # The model whose every item loses a file deleted here, and nil when no item does.
  defp losing_model(%{model_items: {_name, 0}}), do: nil
  defp losing_model(%{model_items: {name, _count}}), do: name
  defp losing_model(%{model: nil}), do: nil
  defp losing_model(%{record: record, model: model}), do: model_name(record, model)

  defp model_name(%EquipmentItem{brand: brand}, model) when is_binary(brand),
    do: "#{brand} #{model.title}"

  defp model_name(_item, model), do: model.title

  # Names the items, or counts them past a few, as Messages.names_or_count/2 does.
  defp model_hint(items) do
    counted = items |> length() |> Format.count(one: "%d item", many: "%d items")

    if name_them?(items),
      do: "#{counted}: #{Format.and_list(items)}. For a manual.",
      else: "#{counted}. For a manual."
  end
end
