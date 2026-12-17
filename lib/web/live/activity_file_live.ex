defmodule Web.ActivityFileLive do
  use Web,
      {:live_view_app_layout,
       access: :team, member_events: ["ask-rename", "cancel-rename", "rename", "delete"]}

  import Web.Components.FilePage
  import Web.Components.Files

  alias App.Model.Activity
  alias App.Model.RecordFile
  alias Web.ActivityLive
  alias Web.Components.FilePage

  # A file's own page, /teams/:subdomain/activities/:id/files/:file_id (#1184): an
  # address to share. Anyone who sees the file and can open its activity opens it
  # (RecordFile.find_visible!/4); for anyone else it is not found, so a member can't
  # tell a Team admins only file from no file. Previous and Next step through every file
  # of the activity the viewer sees, newest first, whatever the tab was showing. The page
  # is Web.Components.FilePage's; a member sends Rename file and Delete file.
  def mount(_params, _session, socket), do: {:ok, FilePage.follow(socket)}

  def handle_params(%{"id" => activity_id, "file_id" => file_id}, _uri, socket) do
    %{current_team: team, team_admin?: team_admin?} = socket.assigns
    activity = ActivityLive.fetch_activity(team, activity_id)

    if !(RecordFile.on?(team) and Activity.takes_files?(activity) and integer?(file_id)),
      do: raise(Web.Status.NotFound)

    viewer = %{team_admin?: team_admin?}
    file = RecordFile.find_visible!(team, activity.id, file_id, viewer)
    files = RecordFile.for_activity(activity, viewer)

    {:noreply, socket |> assign(activity: activity) |> FilePage.show(file, files)}
  end

  defp integer?(id), do: match?({_integer, ""}, Integer.parse(id))

  def handle_event("access", _params, socket), do: {:noreply, FilePage.access(socket)}
  def handle_event("ask-rename", _params, socket), do: {:noreply, FilePage.ask_rename(socket)}

  def handle_event("cancel-rename", _params, socket),
    do: {:noreply, FilePage.cancel_rename(socket)}

  def handle_event("rename", params, socket), do: {:noreply, FilePage.rename(socket, params)}

  def handle_event("delete", _params, socket) do
    %{current_team: team, activity: activity} = socket.assigns
    {:noreply, FilePage.delete(socket, tab_path(team, on(activity)))}
  end

  def handle_info(message, socket) do
    %{current_team: team, activity: activity, file: file} = socket.assigns

    if FilePage.changed?(file, message) do
      files = RecordFile.for_activity(activity, FilePage.who(socket.assigns))
      {:noreply, FilePage.refresh(socket, files, tab_path(team, on(activity)))}
    else
      {:noreply, socket}
    end
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Activities" path={~p"/teams/#{@current_team}/activities"} />
      <:item label={@activity.ref_id} path={~p"/teams/#{@current_team}/activities/#{@activity.id}"} />
      <:item label="Files" path={tab_path(@current_team, on(@activity))} />
      <:item label={@file.name} />
    </.breadcrumbs>
    <.file_page
      team={@current_team}
      on={on(@activity)}
      file={@file}
      files={@files}
      index={@index}
      on_text={"#{@activity.ref_id}: #{@activity.title}"}
      on_path={~p"/teams/#{@current_team}/activities/#{@activity.id}"}
      added_by={@added_by}
      team_admin?={@team_admin?}
      may_delete?={@may_delete?}
      delete_confirm={@delete_confirm}
      renaming={@renaming}
    />
    """
  end
end
