defmodule Web.EquipmentNameFormLive do
  use Web, :live_view_app_layout

  alias App.Adapter.D4H
  alias App.Model.EquipmentKind
  alias App.Model.EquipmentPlace
  alias App.Operation.ChangeEquipmentCategory
  alias App.Operation.ChangeEquipmentPlace
  alias App.ViewModel.EquipmentNameFormViewModel

  def mount(params, _session, socket) do
    team = socket.assigns.current_team
    action = socket.assigns.live_action
    record = find!(action, team, params["id"])

    cond do
      action == :new_category and not D4H.records?(team) ->
        {:ok, push_navigate(socket, to: ~p"/teams/#{team}/equipment/settings/categories")}

      match?(%EquipmentKind{organization_owned: true}, record) ->
        {:ok, push_navigate(socket, to: ~p"/teams/#{team}/equipment/categories/#{record.id}")}

      true ->
        form = %EquipmentNameFormViewModel{kind: kind(action), title: record && record.title}

        socket =
          socket
          |> assign(page_title: page_title(action, record), record: record, form_data: form)
          |> assign_form(EquipmentNameFormViewModel.changeset(form))

        {:ok, socket}
    end
  end

  defp find!(:place, team, id), do: EquipmentPlace.find!(team, id)
  defp find!(:category, team, id), do: EquipmentKind.find!(team, id)
  defp find!(:new_category, _team, _id), do: nil

  defp kind(:place), do: :place
  defp kind(_category), do: :category

  defp page_title(:new_category, nil), do: "Add category"
  defp page_title(_action, record), do: "Rename #{record.title}"

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={~p"/teams/#{@current_team}/equipment"} />
      <:item label="Equipment settings" path={tab_path(@current_team, @live_action)} />
      <:item
        :if={@record}
        label={@record.title}
        path={record_path(@current_team, @live_action, @record)}
      />
      <:item label={if @record, do: "Rename", else: "Add category"} />
    </.breadcrumbs>
    <h1 class="title">{@page_title}</h1>

    <.form for={@form} id="name-form" phx-change="validate" phx-submit="save" class="measure">
      <.error_summary form={@form} />
      <div class="max-w-sm">
        <.input field={@form[:title]} label="Name" />
        <.input
          :if={@live_action == :new_category}
          field={@form[:item_type]}
          type="select"
          label="Type"
          options={EquipmentNameFormViewModel.types()}
        />
      </div>
      <.form_actions>
        <.button variant={:success} phx-disable-with="Saving…">{save_label(@live_action)}</.button>
        <.button id="name-cancel" navigate={cancel_path(@current_team, @live_action, @record)}>
          Cancel
        </.button>
      </.form_actions>
    </.form>
    """
  end

  defp save_label(:place), do: "Save place"
  defp save_label(:category), do: "Save category"
  defp save_label(:new_category), do: "Add category"

  defp tab_path(team, :place), do: ~p"/teams/#{team}/equipment/settings/places"
  defp tab_path(team, _category), do: ~p"/teams/#{team}/equipment/settings/categories"

  defp record_path(team, :place, record), do: ~p"/teams/#{team}/equipment/places/#{record.id}"

  defp record_path(team, :category, record),
    do: ~p"/teams/#{team}/equipment/categories/#{record.id}"

  defp cancel_path(team, :new_category, nil), do: tab_path(team, :new_category)
  defp cancel_path(team, action, record), do: record_path(team, action, record)

  def handle_event("validate", %{"form" => params}, socket) do
    changeset =
      socket.assigns.form_data
      |> EquipmentNameFormViewModel.changeset(params)
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"form" => params}, socket) do
    %{current_team: team, current_user: user, record: record, live_action: action} =
      socket.assigns

    action
    |> save(team, record, params, {user, DateTime.utc_now()})
    |> saved(socket, params)
  end

  defp save(:place, team, record, params, {user, now}),
    do: ChangeEquipmentPlace.rename(team, record, params, user, now)

  defp save(:category, team, record, params, {user, now}),
    do: ChangeEquipmentCategory.rename(team, record, params, user, now)

  defp save(:new_category, team, nil, params, {user, now}),
    do: ChangeEquipmentCategory.add(team, params, user, now)

  defp saved({:ok, saved}, socket, params) do
    %{current_team: team, live_action: action} = socket.assigns
    title = (saved && saved.title) || params["title"]

    {:noreply,
     socket
     |> put_flash(:info, "Saved #{title}.")
     |> push_navigate(to: saved_path(team, action, saved))}
  end

  defp saved({:error, %Ecto.Changeset{} = changeset}, socket, _params),
    do: {:noreply, assign_form(socket, changeset)}

  defp saved({:error, text}, socket, _params), do: {:noreply, put_flash(socket, :error, text)}

  defp saved_path(team, :new_category, _saved), do: tab_path(team, :new_category)
  defp saved_path(team, action, nil), do: tab_path(team, action)
  defp saved_path(team, action, saved), do: record_path(team, action, saved)

  defp assign_form(socket, changeset), do: assign(socket, :form, to_form(changeset, as: "form"))
end
