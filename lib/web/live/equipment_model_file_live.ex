defmodule Web.EquipmentModelFileLive do
  use Web,
      {:live_view_app_layout,
       access: :team, member_events: ["ask-rename", "cancel-rename", "rename", "delete"]}

  import Web.Components.FilePage
  import Web.Components.Files

  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
  alias App.Model.RecordFile
  alias Web.Components.FilePage

  # A model's file on a page under the model,
  # /teams/:subdomain/equipment/models/:id/files/:file_id, so it opens with no items, and
  # its way back is the model's Files tab. The same file opens under each item too
  # (Web.EquipmentFileLive). Anyone who sees the file opens it
  # (RecordFile.find_visible_on_model!/3); for anyone else it is not found. Previous and
  # Next step through the model's files. The page is Web.Components.FilePage's.
  def mount(_params, _session, socket), do: {:ok, FilePage.follow(socket)}

  def handle_params(%{"id" => model_id, "file_id" => file_id}, _uri, socket) do
    %{current_team: team, team_admin?: team_admin?} = socket.assigns
    if !(RecordFile.on?(team) and integer?(file_id)), do: raise(Web.Status.NotFound)

    model = EquipmentModel.find!(team, model_id)
    brand = EquipmentBrand.for_model(model)
    viewer = %{team_admin?: team_admin?}
    file = RecordFile.find_visible_on_model!(model, file_id, viewer)
    files = RecordFile.for_model(model, viewer)

    {:noreply,
     socket
     |> assign(
       model: model,
       brand: brand,
       model_name: EquipmentItem.model_label(%{brand: brand && brand.title, model: model.title})
     )
     |> FilePage.show(file, files)}
  end

  defp integer?(id), do: match?({_integer, ""}, Integer.parse(id))

  def handle_event("access", _params, socket), do: {:noreply, FilePage.access(socket)}
  def handle_event("ask-rename", _params, socket), do: {:noreply, FilePage.ask_rename(socket)}

  def handle_event("cancel-rename", _params, socket),
    do: {:noreply, FilePage.cancel_rename(socket)}

  def handle_event("rename", params, socket), do: {:noreply, FilePage.rename(socket, params)}

  def handle_event("delete", _params, socket) do
    %{current_team: team, model: model} = socket.assigns
    {:noreply, FilePage.delete(socket, tab_path(team, on(model)))}
  end

  def handle_info(message, socket) do
    %{current_team: team, model: model, file: file} = socket.assigns

    if FilePage.changed?(file, message) do
      files = RecordFile.for_model(model, FilePage.who(socket.assigns))
      {:noreply, FilePage.refresh(socket, files, tab_path(team, on(model)))}
    else
      {:noreply, socket}
    end
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={@team_admin? && ~p"/teams/#{@current_team}/equipment"} />
      <:item
        label="Equipment settings"
        path={@team_admin? && ~p"/teams/#{@current_team}/equipment/settings"}
      />
      <:item
        :if={@brand}
        label={@brand.title}
        path={@team_admin? && ~p"/teams/#{@current_team}/equipment/brands/#{@brand.id}"}
      />
      <:item label={@model.title} path={~p"/teams/#{@current_team}/equipment/models/#{@model.id}"} />
      <:item label="Files" path={tab_path(@current_team, on(@model))} />
      <:item label={@file.name} />
    </.breadcrumbs>
    <.file_page
      team={@current_team}
      on={on(@model)}
      file={@file}
      files={@files}
      index={@index}
      on_text={@model_name}
      on_path={~p"/teams/#{@current_team}/equipment/models/#{@model.id}"}
      added_by={@added_by}
      team_admin?={@team_admin?}
      may_delete?={@may_delete?}
      delete_confirm={@delete_confirm}
      renaming={@renaming}
    />
    """
  end
end
