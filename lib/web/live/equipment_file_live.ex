defmodule Web.EquipmentFileLive do
  use Web,
      {:live_view_app_layout,
       access: :team, member_events: ["ask-rename", "cancel-rename", "rename", "delete"]}

  import Web.Components.FilePage
  import Web.Components.Files

  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
  alias App.Model.RecordFile
  alias Web.Components.FilePage

  # A file's own page on an equipment item, /teams/:subdomain/equipment/:id/files/:file_id
  # (#1184 Part 3): the item's own file, or its model's, which opens under any item of
  # the model. Anyone who sees the file opens it (RecordFile.find_visible_on_item!/4);
  # for anyone else it is not found. Previous and Next step through the item's files and
  # its model's. The page is Web.Components.FilePage's, as on an activity. From its model's
  # page the model's file opens there instead, Web.EquipmentModelFileLive.
  def mount(_params, _session, socket), do: {:ok, FilePage.follow(socket)}

  def handle_params(%{"id" => item_id, "file_id" => file_id}, _uri, socket) do
    %{current_team: team, team_admin?: team_admin?} = socket.assigns
    if !(RecordFile.on?(team) and integer?(file_id)), do: raise(Web.Status.NotFound)

    item = EquipmentItem.find!(team, item_id)
    model = EquipmentModel.for_item(item)
    viewer = %{team_admin?: team_admin?}
    file = RecordFile.find_visible_on_item!(item, model, file_id, viewer)
    files = RecordFile.for_item(item, model, viewer)

    {:noreply, socket |> assign(item: item, model: model) |> FilePage.show(file, files)}
  end

  defp integer?(id), do: match?({_integer, ""}, Integer.parse(id))

  def handle_event("access", _params, socket), do: {:noreply, FilePage.access(socket)}
  def handle_event("ask-rename", _params, socket), do: {:noreply, FilePage.ask_rename(socket)}

  def handle_event("cancel-rename", _params, socket),
    do: {:noreply, FilePage.cancel_rename(socket)}

  def handle_event("rename", params, socket), do: {:noreply, FilePage.rename(socket, params)}

  def handle_event("delete", _params, socket) do
    %{current_team: team, item: item} = socket.assigns
    {:noreply, FilePage.delete(socket, tab_path(team, on(item)))}
  end

  def handle_info(message, socket) do
    %{current_team: team, item: item, model: model, file: file} = socket.assigns

    if FilePage.changed?(file, message) do
      files = RecordFile.for_item(item, model, FilePage.who(socket.assigns))
      {:noreply, FilePage.refresh(socket, files, tab_path(team, on(item)))}
    else
      {:noreply, socket}
    end
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={@team_admin? && ~p"/teams/#{@current_team}/equipment"} />
      <:item label={@item.title} path={~p"/teams/#{@current_team}/equipment/#{@item.id}"} />
      <:item label="Files" path={tab_path(@current_team, on(@item))} />
      <:item label={@file.name} />
    </.breadcrumbs>
    <.file_page
      team={@current_team}
      on={on(@item)}
      file={@file}
      files={@files}
      index={@index}
      on_text={on_text(@file, @item)}
      on_path={on_path(@current_team, @file, @item)}
      added_by={@added_by}
      team_admin?={@team_admin?}
      may_delete?={@may_delete?}
      delete_confirm={@delete_confirm}
      renaming={@renaming}
    />
    """
  end

  # A model's file is the model's, though it opens under the item here.
  defp on_text(%RecordFile{equipment_model: %EquipmentModel{}}, item),
    do: EquipmentItem.model_label(item)

  defp on_text(_file, item), do: item.title

  defp on_path(team, %RecordFile{equipment_model: %EquipmentModel{id: id}}, _item),
    do: ~p"/teams/#{team}/equipment/models/#{id}"

  defp on_path(team, _file, item), do: ~p"/teams/#{team}/equipment/#{item.id}"
end
