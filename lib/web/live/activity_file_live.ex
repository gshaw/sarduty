defmodule Web.ActivityFileLive do
  use Web, {:live_view_app_layout, access: :team, member_events: ["delete"]}

  import Web.Components.Files

  alias App.Model.Activity
  alias App.Model.RecordFile
  alias App.Operation.DeleteFile
  alias App.Operation.SetFileAccess
  alias Service.Format
  alias Web.ActivityLive

  # A file's own page, /teams/:subdomain/activities/:id/files/:file_id (#1184): an
  # address to share. Anyone who sees the file and can open its activity opens it
  # (RecordFile.find_visible!/4); for anyone else it is not found, so a member can't
  # tell a Team admins only file from no file. Previous and Next step through every file
  # of the activity the viewer sees, newest first, whatever the tab was showing.
  #
  # The file shows whole: a photo, or a PDF in a frame. A phone draws no PDF inside a
  # page, so it gets the first page's picture and Open. The sidebar has the facts, the
  # Team admins only switch for a team admin, and Actions: Download, and Delete file for
  # whoever may delete it (DeleteFile.may?/2), the one event a member sends.
  def handle_params(%{"id" => activity_id, "file_id" => file_id}, _uri, socket) do
    %{current_team: team, team_admin?: team_admin?} = socket.assigns
    activity = ActivityLive.fetch_activity(team, activity_id)

    if !(RecordFile.on?(team) and Activity.takes_files?(activity) and integer?(file_id)),
      do: raise(Web.Status.NotFound)

    viewer = %{team_admin?: team_admin?}
    file = RecordFile.find_visible!(team, activity.id, file_id, viewer)
    files = RecordFile.for_activity(activity, viewer)
    index = Enum.find_index(files, &(&1.id == file.id))
    now = DateTime.utc_now()

    {:noreply,
     assign(socket,
       page_title: file.name,
       activity: activity,
       file: file,
       files: files,
       index: index,
       added_by: added_by([file], team, now)[file.id],
       may_delete?: DeleteFile.may?(file, who(socket.assigns)),
       delete_confirm: Web.DeleteConfirm.file(file)
     )}
  end

  defp integer?(id), do: match?({_integer, ""}, Integer.parse(id))

  defp who(assigns),
    do: %{
      team_admin?: assigns.team_admin?,
      member: assigns.current_member,
      user: assigns.current_user
    }

  def handle_event("access", _params, socket) do
    %{current_team: team, file: file} = socket.assigns

    case SetFileAccess.call(team, file, !file.admins_only) do
      {:ok, changed} ->
        text =
          if changed.admins_only,
            do: "Team admins only turned on.",
            else: "Team admins only turned off."

        {:noreply,
         socket
         |> assign(file: %{file | admins_only: changed.admins_only})
         |> put_flash(:info, text)}

      {:error, _reason} ->
        {:noreply, socket}
    end
  end

  def handle_event("delete", _params, %{assigns: %{may_delete?: false}} = socket),
    do: {:noreply, socket}

  def handle_event("delete", _params, socket) do
    %{current_team: team, file: file, activity: activity} = socket.assigns

    case DeleteFile.call(team, file, who(socket.assigns)) do
      :ok ->
        {:noreply,
         socket
         |> put_flash(:info, "Deleted #{file.name}.")
         |> push_navigate(to: tab_path(team, activity.id))}

      {:error, :not_yours} ->
        {:noreply, socket}
    end
  end

  def render(assigns) do
    assigns =
      assign(assigns,
        previous: assigns.index > 0 && Enum.at(assigns.files, assigns.index - 1),
        next: Enum.at(assigns.files, assigns.index + 1),
        on: "#{assigns.activity.ref_id}: #{assigns.activity.title}",
        activity_path: ~p"/teams/#{assigns.current_team}/activities/#{assigns.activity.id}"
      )

    ~H"""
    <.breadcrumbs>
      <:item label="Activities" path={~p"/teams/#{@current_team}/activities"} />
      <:item label={@activity.ref_id} path={~p"/teams/#{@current_team}/activities/#{@activity.id}"} />
      <:item label="Files" path={tab_path(@current_team, @activity.id)} />
      <:item label={@file.name} />
    </.breadcrumbs>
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
            patch={page_path(@current_team, @previous)}
          >
            Previous
          </.link>
          <span :if={!@previous} class="hint">Previous</span>
          <span id="file-position" class="hint">
            {Format.number(@index + 1)} of {Format.number(length(@files))}
          </span>
          <.link :if={@next} id="file-next" class="link" patch={page_path(@current_team, @next)}>Next</.link>
          <span :if={!@next} class="hint">Next</span>
        </p>
        <.file_view file={@file} team={@current_team} />
      </main>
      <aside class="file-page-side">
        <dl id="file-facts">
          <dt>On</dt>
          <dd>
            <.a id="file-on" navigate={@activity_path}>{@on}</.a>
          </dd>
          <div :if={@added_by}>
            <dt>Added by</dt>
            <dd id="file-added-by">{@added_by}</dd>
          </div>
          <dt>Added</dt>
          <dd id="file-added">{Format.datetime_medium(@file.inserted_at, @current_team.timezone)}</dd>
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
                  href={file_path(@current_team, @file, :original, download: true)}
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

  # A photo whole; a PDF in a frame on a computer, and on a phone its first page and Open.
  defp file_view(%{file: %{kind: :photo}} = assigns) do
    ~H"""
    <div id="file-view" class="file-view">
      <img
        id="file-photo"
        src={file_path(@team, @file, :show)}
        alt={@file.name}
        width={@file.width}
        height={@file.height}
      />
    </div>
    """
  end

  defp file_view(assigns) do
    ~H"""
    <div id="file-view" class="file-view is-document">
      <iframe
        id="file-frame"
        class="file-view-frame"
        src={file_path(@team, @file, :original)}
        title={@file.name}
        loading="lazy"
      ></iframe>
      <div class="file-view-phone">
        <.picture
          id="file-first-page"
          file={%{@file | admins_only: false}}
          team={@team}
          class="is-page"
        />
        <.button id="file-open" href={file_path(@team, @file, :original)}>Open</.button>
      </div>
    </div>
    """
  end
end
