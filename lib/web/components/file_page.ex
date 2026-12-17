defmodule Web.Components.FilePage do
  @moduledoc """
  A file's own page (#1184), on an activity, an equipment item, or an equipment model:
  its title, Previous and Next, the file shown whole, and a sidebar with its facts, the
  Team admins only switch for a team admin, and Actions. The LiveView finds the file and
  its record's files through RecordFile's scope, gives them to `show/3`, draws its
  breadcrumbs, and hands each event to the function of its name here: `access`,
  `ask-rename`, `cancel-rename`, `rename`, and `delete`.

  An open page follows the team's topic (`follow/1`), so a file someone else renames
  shows its new name, and one that's gone goes back to the list. The LiveView asks
  `changed?/2` of each message, and gives `refresh/3` the files as they are now.

  The file shows whole: a photo, or a PDF in a frame, with a download bar under it. The
  frame is the browser's own PDF viewer, an empty dark box until it has the file, so the
  PDF's first page shows faded over it with Loading the PDF… until then (the PdfFrame
  hook). A phone draws no PDF inside a page, so it gets the first page's picture and
  Open. Any other type has nothing to show, so it gets a download card in its place.
  """

  use Phoenix.Component

  import Phoenix.LiveView, only: [connected?: 1, put_flash: 3, push_navigate: 2]
  import Web.Components.A
  import Web.Components.Core
  import Web.Components.Files
  import Web.Components.Messages, only: [confirm_dialog: 1]

  alias App.Model.EquipmentModel
  alias App.Model.RecordFile
  alias App.Model.Team
  alias App.Operation.DeleteFile
  alias App.Operation.RenameFile
  alias App.Operation.SetFileAccess
  alias Phoenix.LiveView.JS
  alias Service.Format

  @doc "Who is on the page, for DeleteFile: `%{team_admin?:, member:, user:}`."
  def who(assigns),
    do: %{
      team_admin?: assigns.team_admin?,
      member: assigns.current_member,
      user: assigns.current_user
    }

  @doc "For mount/3: follows the team's topic while the page is open."
  def follow(socket) do
    if connected?(socket),
      do: Phoenix.PubSub.subscribe(App.PubSub, Team.topic(socket.assigns.current_team.id))

    socket
  end

  @doc "Assigns the page's `file`, its place in `files`, and what the person may do to it."
  def show(socket, %RecordFile{} = file, files),
    do: socket |> assign(renaming: nil) |> put_file(file, files)

  defp put_file(socket, file, files) do
    %{current_team: team} = socket.assigns

    assign(socket,
      page_title: file.name,
      file: file,
      files: files,
      index: Enum.find_index(files, &(&1.id == file.id)),
      added_by: added_by([file], team, DateTime.utc_now())[file.id],
      may_delete?: DeleteFile.may?(file, who(socket.assigns)),
      delete_confirm: Web.DeleteConfirm.file(file, model_items(file))
    )
  end

  # A model's file goes from every item of the model, retired ones too (#1184 R41).
  defp model_items(%RecordFile{equipment_model: %EquipmentModel{} = model}),
    do: {model.title, model |> EquipmentModel.item_titles() |> length()}

  defp model_items(_file), do: nil

  @doc "Whether a message on the team's topic says the files of the file's record changed."
  def changed?(%RecordFile{activity_id: id}, {:activity_changed, id}), do: true

  def changed?(
        %RecordFile{activity_id: nil, equipment_item_id: item_id, equipment_model_id: model_id},
        {:item_files_changed, item_id, model_id}
      ),
      do: true

  def changed?(_file, _message), do: false

  @doc """
  The page's file as it is now, from `files`, its record's, or `back` to the list when it
  isn't one of them now.
  """
  def refresh(socket, files, back) do
    %{id: id, name: name} = socket.assigns.file

    case Enum.find(files, &(&1.id == id)) do
      nil -> socket |> put_flash(:info, "#{name} is no longer here.") |> push_navigate(to: back)
      file -> put_file(socket, file, files)
    end
  end

  @doc "Opens the rename dialog, with `error` over its box when the last answer was refused."
  def ask_rename(socket, error \\ nil)
  def ask_rename(%{assigns: %{may_delete?: false}} = socket, _error), do: socket

  # Its own id each time, so the next one opens again.
  def ask_rename(socket, error) do
    {words, ending} = RenameFile.split(socket.assigns.file.name)
    id = "file-rename-dialog-#{System.unique_integer([:positive])}"
    name = if error, do: "", else: words
    assign(socket, renaming: %{id: id, name: name, ending: ending, error: error})
  end

  def cancel_rename(socket), do: assign(socket, renaming: nil)

  @doc "Renames the page's `file` to the dialog's `name`, for whoever may delete it."
  def rename(socket, %{"name" => typed}) do
    %{current_team: team, file: file, files: files} = socket.assigns

    case RenameFile.call(team, file, typed, who(socket.assigns)) do
      {:ok, %{name: name}} ->
        file = %{file | name: name}
        files = Enum.map(files, &if(&1.id == file.id, do: file, else: &1))
        socket |> show(file, files) |> put_flash(:info, "Renamed to #{name}.")

      {:error, :blank} ->
        ask_rename(socket, RenameFile.error_text(:blank))

      {:error, reason} ->
        socket |> cancel_rename() |> put_flash(:error, RenameFile.error_text(reason))
    end
  end

  @doc "Flips Team admins only on the page's `file`, a team admin's event."
  def access(socket) do
    %{current_team: team, file: file} = socket.assigns

    case SetFileAccess.call(team, file, !file.admins_only) do
      {:ok, changed} ->
        text =
          if changed.admins_only,
            do: "Team admins only turned on.",
            else: "Team admins only turned off."

        socket
        |> Phoenix.Component.assign(file: %{file | admins_only: changed.admins_only})
        |> put_flash(:info, text)

      {:error, _reason} ->
        socket
    end
  end

  @doc "Deletes the page's `file` for whoever may, then goes to `back`, the list it was on."
  def delete(%{assigns: %{may_delete?: false}} = socket, _back), do: socket

  def delete(socket, back) do
    %{current_team: team, file: file} = socket.assigns

    case DeleteFile.call(team, file, who(socket.assigns)) do
      :ok -> socket |> put_flash(:info, "Deleted #{file.name}.") |> push_navigate(to: back)
      {:error, :not_yours} -> socket
    end
  end

  attr :team, Team, required: true
  attr :on, :any, required: true, doc: "Files.on/1's, where the file shows"
  attr :file, RecordFile, required: true
  attr :files, :list, required: true, doc: "every file of the record the viewer sees"
  attr :index, :integer, required: true, doc: "the file's place in `files`"
  attr :on_text, :string, required: true, doc: "the name of the record the file is on"
  attr :on_path, :string, required: true, doc: "that record's page"
  attr :added_by, :string, default: nil
  attr :team_admin?, :boolean, required: true
  attr :may_delete?, :boolean, required: true, doc: "DeleteFile.may?/2, and to rename it"
  attr :delete_confirm, :list, required: true
  attr :renaming, :map, default: nil, doc: "ask_rename/2's, while its dialog is open"

  @doc "Everything under the breadcrumbs."
  def file_page(assigns) do
    assigns =
      assign(assigns,
        previous: assigns.index > 0 && Enum.at(assigns.files, assigns.index - 1),
        next: Enum.at(assigns.files, assigns.index + 1)
      )

    ~H"""
    <h1 class="title">
      {@file.name}
      <.badge :if={@file.admins_only} id="file-admins-only-badge">Team admins only</.badge>
    </h1>

    <div class="file-page">
      <main class="file-page-main">
        <p id="file-steps" class="file-steps">
          <.link
            :if={@previous}
            id="file-previous"
            class="link"
            patch={page_path(@team, @on, @previous)}
          >
            Previous
          </.link>
          <span :if={!@previous} class="hint">Previous</span>
          <span id="file-position" class="hint">
            {Format.number(@index + 1)} of {Format.number(length(@files))}
          </span>
          <.link :if={@next} id="file-next" class="link" patch={page_path(@team, @on, @next)}>Next</.link>
          <span :if={!@next} class="hint">Next</span>
        </p>
        <.file_view file={@file} team={@team} on={@on} />
        <.download
          :if={shown?(@file)}
          id="file-bar-download"
          class="is-bar"
          file={@file}
          team={@team}
          on={@on}
        />
      </main>
      <aside class="file-page-side">
        <dl id="file-facts">
          <dt id="file-on-label">{on_label(@file)}</dt>
          <dd><.a id="file-on" navigate={@on_path}>{@on_text}</.a></dd>
          <div :if={@added_by}>
            <dt>Added by</dt>
            <dd id="file-added-by">{@added_by}</dd>
          </div>
          <dt>Added</dt>
          <dd id="file-added">{Format.datetime_medium(@file.inserted_at, @team.timezone)}</dd>
          <dt>Size</dt>
          <dd id="file-size">{size_text(@file)}</dd>
        </dl>
        <.switch
          :if={@team_admin?}
          id="file-admins-only"
          label="Team admins only"
          checked={@file.admins_only}
          phx-click="access"
          class="mt-6"
        >
          Members don't see this file.
        </.switch>
        <dl class="mt-6">
          <dt>Actions</dt>
          <dd>
            <ul id="file-actions" class="action-list">
              <li :if={@may_delete?}>
                <.a id="file-rename" href="#" phx-click="ask-rename">Rename file</.a>
              </li>
              <li>
                <.a
                  id="file-download"
                  href={file_path(@team, @on, @file, :original, download: true)}
                >Download file</.a>
              </li>
              <li :if={@may_delete?}>
                <.a
                  id="file-delete"
                  href="#"
                  phx-click="delete"
                  phx-disable-with="Deleting…"
                  {@delete_confirm}
                >Delete file</.a>
              </li>
            </ul>
          </dd>
        </dl>
      </aside>
    </div>
    <.rename_dialog :if={@renaming} renaming={@renaming} />
    """
  end

  defp on_label(%RecordFile{activity_id: id}) when is_integer(id), do: "Activity"
  defp on_label(%RecordFile{equipment_model_id: id}) when is_integer(id), do: "Model"
  defp on_label(%RecordFile{}), do: "Item"

  attr :renaming, :map, required: true

  defp rename_dialog(assigns) do
    ~H"""
    <.confirm_dialog
      id={@renaming.id}
      phx-hook="AskDialog"
      phx-mounted={JS.ignore_attributes(["open"])}
      data-confirm-event="rename"
      data-cancel-event="cancel-rename"
      question="Rename this file"
      action="Rename"
    >
      <div class={["confirm-dialog-field", @renaming.error && "field-error"]}>
        <label for="file-name">Name</label>
        <span :if={@renaming.ending != ""} id="file-name-hint" class="hint">
          It keeps its ending, {@renaming.ending}.
        </span>
        <.error :if={@renaming.error} id="file-name-error">{@renaming.error}</.error>
        <input
          type="text"
          id="file-name"
          name="name"
          value={@renaming.name}
          class={@renaming.error && "is-invalid"}
          aria-describedby={@renaming.ending != "" && "file-name-hint"}
          autocomplete="off"
          required
        />
      </div>
    </.confirm_dialog>
    """
  end

  attr :file, RecordFile, required: true
  attr :team, :any, required: true
  attr :on, :any, required: true

  defp file_view(%{file: %{kind: :photo}} = assigns) do
    ~H"""
    <div id="file-view" class="file-view">
      <img
        id="file-photo"
        src={file_path(@team, @on, @file, :show)}
        alt={@file.name}
        width={@file.width}
        height={@file.height}
      />
    </div>
    """
  end

  defp file_view(%{file: %{content_type: "application/pdf"}} = assigns) do
    ~H"""
    <div id="file-view" class="file-view is-document">
      <%!-- Previous and Next patch, so the id names the file: a new file is a new frame. --%>
      <div
        id={"file-frame-#{@file.id}"}
        class="file-view-frame"
        phx-hook="PdfFrame"
        phx-update="ignore"
        data-src={file_path(@team, @on, @file, :original)}
        data-title={@file.name}
      >
        <div class="file-frame-loading">
          <img :if={picture?(@file)} src={file_path(@team, @on, @file, :tile)} alt="" />
          <.spinner class="busy-photo-status">Loading the PDF…</.spinner>
        </div>
      </div>
      <div class="file-view-phone">
        <.picture
          id="file-first-page"
          file={%{@file | admins_only: false}}
          team={@team}
          on={@on}
          class="is-page"
        />
        <.button id="file-open" href={file_path(@team, @on, @file, :original)}>Open</.button>
      </div>
    </div>
    """
  end

  defp file_view(assigns) do
    ~H"""
    <div id="file-view" class="file-view is-other">
      <.download id="file-plain-download" class="is-card" file={@file} team={@team} on={@on} />
    </div>
    """
  end

  defp shown?(%RecordFile{kind: :photo}), do: true
  defp shown?(%RecordFile{content_type: "application/pdf"}), do: true
  defp shown?(%RecordFile{}), do: false

  attr :id, :string, required: true
  attr :class, :string, required: true
  attr :file, RecordFile, required: true
  attr :team, :any, required: true
  attr :on, :any, required: true

  defp download(assigns) do
    ~H"""
    <a
      id={@id}
      class={["file-download", @class]}
      href={file_path(@team, @on, @file, :original, download: true)}
      aria-label={"Download #{@file.name}"}
    >
      <span class="file-download-icon"><.icon name="download" /></span>
      <span class="file-download-type">{type_text(@file)}</span>
      <span class="file-download-name">{@file.name}</span>
      <span class="hint">{Format.file_size(@file.size)}</span>
    </a>
    """
  end
end
