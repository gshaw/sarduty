defmodule Web.EquipmentBrandFormLive do
  use Web, :live_view_app_layout

  alias App.Adapter.D4H
  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentModel
  alias App.Operation.ChangeEquipmentBrand
  alias App.Operation.ChangeEquipmentModel
  alias App.ViewData.EquipmentSettings
  alias App.ViewModel.EquipmentNameFormViewModel

  def mount(%{"id" => id}, _session, socket) do
    team = socket.assigns.current_team
    record = find!(socket.assigns.live_action, team, id)
    brand = brand(team, record)

    if record.organization_owned do
      {:ok, push_navigate(socket, to: brand_path(team, brand, record))}
    else
      changeset =
        EquipmentNameFormViewModel.changeset(%EquipmentNameFormViewModel{
          kind: socket.assigns.live_action,
          title: record.title
        })

      socket =
        socket
        |> assign(page_title: "Rename #{record.title}", record: record, brand: brand)
        |> assign_form(changeset)

      {:ok, socket}
    end
  end

  defp find!(:brand, team, id), do: EquipmentBrand.find!(team, id)
  defp find!(:model, team, id), do: EquipmentModel.find!(team, id)

  defp brand(_team, %EquipmentBrand{} = brand), do: brand

  defp brand(team, %EquipmentModel{} = model),
    do: EquipmentBrand.get_by_d4h_id(team, model.d4h_brand_id)

  defp brand_path(team, nil, _record), do: ~p"/teams/#{team}/equipment/settings"
  defp brand_path(team, brand, _record), do: ~p"/teams/#{team}/equipment/brands/#{brand.id}"

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={~p"/teams/#{@current_team}/equipment"} />
      <:item label="Equipment settings" path={~p"/teams/#{@current_team}/equipment/settings"} />
      <:item :if={@brand} label={@brand.title} path={brand_path(@current_team, @brand, @record)} />
      <:item label="Rename" />
    </.breadcrumbs>
    <h1 class="title">{@page_title}</h1>

    <.form for={@form} id="rename-form" phx-change="validate" phx-submit="save" class="measure">
      <.error_summary form={@form} />
      <div class="max-w-sm">
        <.input field={@form[:title]} label="Name" phx-debounce="200" />
      </div>
      <.warning_text :if={@warning} id="merge-warning">{@warning}</.warning_text>
      <input :if={@warning} type="hidden" name="warned_id" value={@warned_id} />
      <.form_actions>
        <.button variant={:success} phx-disable-with="Saving…">{save_label(@live_action, @warning)}</.button>
        <.button id="rename-cancel" navigate={brand_path(@current_team, @brand, @record)}>
          Cancel
        </.button>
      </.form_actions>
    </.form>
    """
  end

  defp save_label(:brand, nil), do: "Save brand"
  defp save_label(:brand, _warning), do: "Merge brands"
  defp save_label(:model, nil), do: "Save model"
  defp save_label(:model, _warning), do: "Merge models"

  def handle_event("validate", %{"form" => params}, socket) do
    changeset =
      %EquipmentNameFormViewModel{
        kind: socket.assigns.live_action,
        title: socket.assigns.record.title
      }
      |> EquipmentNameFormViewModel.changeset(params)
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  # The warned brand comes from the page, so a merge needs a warning the browser showed.
  def handle_event("save", %{"form" => params} = event, socket) do
    socket.assigns.live_action
    |> rename(socket.assigns, params, warned_id(event["warned_id"]))
    |> saved(socket)
  end

  defp warned_id(nil), do: nil

  defp warned_id(text) do
    case Integer.parse(text) do
      {id, ""} -> id
      _other -> nil
    end
  end

  defp rename(:brand, assigns, params, warned_id),
    do:
      ChangeEquipmentBrand.rename(
        assigns.current_team,
        assigns.record,
        params,
        warned_id,
        assigns.current_user,
        DateTime.utc_now()
      )

  defp rename(:model, assigns, params, warned_id),
    do:
      ChangeEquipmentModel.rename(
        assigns.current_team,
        assigns.record,
        params,
        warned_id,
        assigns.current_user,
        DateTime.utc_now()
      )

  defp saved({:ok, :merged, destination}, socket) do
    message = "Merged #{socket.assigns.record.title} into #{destination.title}."
    {:noreply, done(socket, message, destination)}
  end

  defp saved({:ok, _renamed, saved}, socket),
    do: {:noreply, done(socket, "Saved #{saved.title}.", saved)}

  defp saved({:warn, changeset}, socket), do: {:noreply, assign_form(socket, changeset)}

  defp saved({:error, %Ecto.Changeset{} = changeset}, socket),
    do: {:noreply, assign_form(socket, changeset)}

  defp saved({:error, text}, socket),
    do: {:noreply, socket |> assign_form(socket.assigns.form.source) |> put_flash(:error, text)}

  defp done(socket, message, saved) do
    team = socket.assigns.current_team
    brand = brand(team, saved) || socket.assigns.brand

    socket
    |> put_flash(:info, message)
    |> push_navigate(to: brand_path(team, brand, saved))
  end

  defp assign_form(socket, changeset) do
    %{current_team: team, record: record, live_action: action} = socket.assigns
    title = Ecto.Changeset.get_field(changeset, :title)
    lists = EquipmentSettings.lists(team)
    plan = if title, do: plan(action, record, title, lists, team)

    socket
    |> assign(form: to_form(refused(changeset, plan), as: "form"))
    |> assign(warned_id: merge_target(plan) && target_id(merge_target(plan)))
    |> assign(warning: warning(plan, action, record, socket.assigns.brand, lists))
  end

  defp plan(:brand, record, title, lists, team),
    do: ChangeEquipmentBrand.plan_rename(record, title, lists, D4H.service(team))

  defp plan(:model, record, title, lists, _team),
    do: ChangeEquipmentModel.plan_rename(record, title, lists)

  defp refused(changeset, {:error, text}),
    do: EquipmentNameFormViewModel.name_error(changeset, text)

  defp refused(changeset, _plan), do: changeset

  defp merge_target({:merge, target, _rows}), do: target
  defp merge_target(_plan), do: nil

  defp target_id(%EquipmentBrand{d4h_brand_id: id}), do: id
  defp target_id(%EquipmentModel{d4h_model_id: id}), do: id

  defp warning({:merge, target, _rows}, :brand, record, _brand, lists),
    do: ChangeEquipmentBrand.merge_warning(record, target, lists)

  defp warning({:merge, target, _rows}, :model, record, brand, lists),
    do: ChangeEquipmentModel.merge_warning(record, target, brand, lists)

  defp warning(_plan, _action, _record, _brand, _lists), do: nil
end
