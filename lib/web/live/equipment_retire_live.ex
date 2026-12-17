defmodule Web.EquipmentRetireLive do
  use Web, :live_view_app_layout

  alias App.Adapter.D4H
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentRetiredReason
  alias App.Operation.RetireEquipmentItem
  alias App.ViewModel.EquipmentRetireFormViewModel

  def mount(%{"id" => id}, _session, socket) do
    team = socket.assigns.current_team
    item = EquipmentItem.find!(team, id)

    if item.status == "retired" do
      {:ok, push_navigate(socket, to: ~p"/teams/#{team}/equipment/#{item.id}")}
    else
      form = RetireEquipmentItem.form(team, DateTime.utc_now())

      socket =
        socket
        |> assign(page_title: "Retire #{item.title}", item: item, form_data: form)
        |> assign(
          reasons:
            team
            |> EquipmentRetiredReason.get_all()
            |> Enum.map(&{&1.title, &1.d4h_retired_reason_id}),
          inside: team.id |> EquipmentItem.get_all() |> EquipmentItem.inside(item) |> length(),
          service_name: D4H.service_name(team)
        )
        |> assign_form(EquipmentRetireFormViewModel.changeset(form))

      {:ok, socket}
    end
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={~p"/teams/#{@current_team}/equipment"} />
      <:item label={@item.title} path={~p"/teams/#{@current_team}/equipment/#{@item.id}"} />
      <:item label="Retire" />
    </.breadcrumbs>
    <h1 class="title">{@page_title}</h1>

    <.form for={@form} id="retire-form" phx-change="validate" phx-submit="save" class="measure">
      <.error_summary form={@form} />
      <div class="max-w-xs">
        <.input field={@form[:retired_on]} type="date" label="Retired on" />
        <.input
          :if={@reasons != []}
          field={@form[:d4h_retired_reason_id]}
          type="select"
          label="Reason (optional)"
          prompt=""
          options={@reasons}
        />
      </div>
      <.input field={@form[:note]} type="textarea" label="Note (optional)" />
      <.warning_text :if={@inside > 0} id="retire-inside-warning" class="mb-3">
        {inside_text(@inside)}
      </.warning_text>
      <.warning_text id="retire-repairs-warning">
        Retiring deletes its open repairs in {@service_name}.
      </.warning_text>
      <.form_actions>
        <.button variant={:danger} phx-disable-with="Retiring…">Retire item</.button>
        <.button id="retire-cancel" navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}"}>
          Cancel
        </.button>
      </.form_actions>
    </.form>
    """
  end

  defp inside_text(count) do
    items = Service.Format.count(count, one: "%d item", many: "%d items")

    if count == 1,
      do: "The #{items} inside it moves out, with no location. It keeps its status.",
      else: "The #{items} inside it move out, with no location. They keep their status."
  end

  def handle_event("validate", %{"form" => params}, socket) do
    changeset =
      socket.assigns.form_data
      |> EquipmentRetireFormViewModel.changeset(params)
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"form" => params}, socket) do
    %{current_team: team, current_user: user, item: item} = socket.assigns

    case RetireEquipmentItem.call(team, item, params, user, DateTime.utc_now()) do
      {:ok, _item} ->
        {:noreply,
         socket
         |> put_flash(:info, "Retired #{item.title}.")
         |> push_navigate(to: ~p"/teams/#{team}/equipment/#{item.id}")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_form(socket, changeset)}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}
    end
  end

  defp assign_form(socket, changeset), do: assign(socket, :form, to_form(changeset, as: "form"))
end
