defmodule Web.EquipmentFileLive do
  use Web, {:live_view_app_layout, access: :team, member_events: ["delete"]}

  import Web.Components.FilePage
  import Web.Components.Files

  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
  alias App.Model.RecordFile
  alias App.Operation.DeleteFile
  alias Web.Components.FilePage

  # A file's own page on an equipment item, /teams/:subdomain/equipment/:id/files/:file_id
  # (#1184 Part 3): the item's own file, or its model's, which opens under any item of
  # the model. Anyone who sees the file opens it (RecordFile.find_visible_on_item!/4);
  # for anyone else it is not found. Previous and Next step through the item's files and
  # its model's. The page is Web.Components.FilePage's, as on an activity.
  def handle_params(%{"id" => item_id, "file_id" => file_id}, _uri, socket) do
    %{current_team: team, team_admin?: team_admin?} = socket.assigns
    if !(RecordFile.on?(team) and integer?(file_id)), do: raise(Web.Status.NotFound)

    item = EquipmentItem.find!(team, item_id)
    model = EquipmentModel.for_item(item)
    viewer = %{team_admin?: team_admin?}
    file = RecordFile.find_visible_on_item!(item, model, file_id, viewer)
    files = RecordFile.for_item(item, model, viewer)

    {:noreply,
     assign(socket,
       page_title: file.name,
       item: item,
       file: file,
       files: files,
       index: Enum.find_index(files, &(&1.id == file.id)),
       added_by: added_by([file], team, DateTime.utc_now())[file.id],
       may_delete?: DeleteFile.may?(file, FilePage.who(socket.assigns)),
       delete_confirm: Web.DeleteConfirm.file(file, model_items(file))
     )}
  end

  defp integer?(id), do: match?({_integer, ""}, Integer.parse(id))

  # A model's file goes from every item of the model, retired ones too (#1184 R41).
  defp model_items(%RecordFile{equipment_model: %EquipmentModel{} = model}),
    do: {model.title, model |> EquipmentModel.item_titles() |> length()}

  defp model_items(_file), do: nil

  def handle_event("access", _params, socket), do: {:noreply, FilePage.access(socket)}

  def handle_event("delete", _params, socket) do
    %{current_team: team, item: item} = socket.assigns
    {:noreply, FilePage.delete(socket, tab_path(team, on(item)))}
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
      on_path={!@file.equipment_model && ~p"/teams/#{@current_team}/equipment/#{@item.id}"}
      added_by={@added_by}
      team_admin?={@team_admin?}
      may_delete?={@may_delete?}
      delete_confirm={@delete_confirm}
    />
    """
  end

  defp on_text(%RecordFile{equipment_model: %EquipmentModel{title: title}}, _item),
    do: "Every #{title}"

  defp on_text(_file, item), do: item.title
end
