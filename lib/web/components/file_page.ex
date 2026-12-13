defmodule Web.Components.FilePage do
  @moduledoc """
  A file's own page (#1184), on an activity or an equipment item: its title, Previous
  and Next, the file shown whole, and a sidebar with its facts, the Team admins only
  switch for a team admin, and Actions. The LiveView finds the file through
  RecordFile's scope, draws its breadcrumbs, and handles the two events with
  `access/1` and `delete/3`.

  The file shows whole: a photo, or a PDF in a frame, with a download bar under it. The
  frame is the browser's own PDF viewer, an empty dark box until it has the file, so the
  PDF's first page shows faded over it with Loading the PDF… until then (the PdfFrame
  hook). A phone draws no PDF inside a page, so it gets the first page's picture and
  Open. Any other type has nothing to show, so it gets a download card in its place.
  """

  use Phoenix.Component

  import Phoenix.LiveView, only: [put_flash: 3, push_navigate: 2]
  import Web.Components.A
  import Web.Components.Core
  import Web.Components.Files

  alias App.Model.RecordFile
  alias App.Model.Team
  alias App.Operation.DeleteFile
  alias App.Operation.SetFileAccess
  alias Service.Format

  @doc "Who is on the page, for DeleteFile: `%{team_admin?:, member:, user:}`."
  def who(assigns),
    do: %{
      team_admin?: assigns.team_admin?,
      member: assigns.current_member,
      user: assigns.current_user
    }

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

  @doc "Deletes the page's `file` for whoever may, then goes to `back`, the Files tab."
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
  attr :on_text, :string, required: true, doc: "On: the record's name"
  attr :on_path, :string, default: nil, doc: "where On opens, or nil for plain text"
  attr :added_by, :string, default: nil
  attr :team_admin?, :boolean, required: true
  attr :may_delete?, :boolean, required: true, doc: "DeleteFile.may?/2"
  attr :delete_confirm, :list, required: true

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
          <dt>On</dt>
          <dd>
            <.a :if={@on_path} id="file-on" navigate={@on_path}>{@on_text}</.a>
            <span :if={!@on_path} id="file-on">{@on_text}</span>
          </dd>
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
              <li>
                <.a
                  id="file-download"
                  icon="download"
                  href={file_path(@team, @on, @file, :original, download: true)}
                >Download</.a>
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
