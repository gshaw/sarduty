defmodule Web.EquipmentItemFormLive do
  use Web, :live_view_app_layout

  alias App.Adapter.D4H
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentKind
  alias App.Model.EquipmentProblem
  alias App.Model.Member
  alias App.Operation.SaveEquipmentItem
  alias App.Repo
  alias App.ViewModel.EquipmentItemFormViewModel

  def mount(params, _session, socket) do
    team = socket.assigns.current_team

    item = if id = params["id"], do: team |> EquipmentItem.find!(id) |> Repo.preload(:member)
    problem = if !item, do: from_problem(team, params["problem"])
    form = item |> EquipmentItemFormViewModel.from_item(team.timezone) |> fill_in(problem)

    socket =
      socket
      |> assign(page_title: page_title(item, socket.assigns.live_action))
      |> assign(item: item, form_data: form, problem: problem)
      |> assign_choices(team, item)
      |> assign(records?: D4H.records?(team), service: D4H.service(team))
      |> assign(service_name: D4H.service_name(team))
      |> assign_form(EquipmentItemFormViewModel.changeset(form, %{}, D4H.service(team)))

    {:ok, socket}
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={~p"/teams/#{@current_team}/equipment"} />
      <:item
        :if={@item}
        label={@item.title}
        path={~p"/teams/#{@current_team}/equipment/#{@item.id}"}
      />
      <:item label={breadcrumb(@live_action)} />
    </.breadcrumbs>
    <h1 class="title">{@page_title}</h1>

    <.banner
      :if={@problem}
      id="equipment-item-from-problem"
      kind={:info}
      title={from_check(@problem, @current_team)}
      class="measure"
    >
      Found in {@problem.equipment_item.title}. Adding it closes the problem.
    </.banner>

    <.form
      for={@form}
      id="equipment-item-form"
      phx-change="validate"
      phx-submit="save"
      class="measure"
    >
      <.error_summary form={@form} />
      <%= if @records? or !@item do %>
        <p :if={!@records?} id="equipment-item-elsewhere" class="hint">
          {@service_name} takes changes to status, barcode, and notes later. Change the rest in {@service_name}.
        </p>
        <.input field={@form[:title]} label="Name" />
        <%= if @records? do %>
          <.input
            field={@form[:item_type]}
            type="select"
            label="Type"
            options={EquipmentItemFormViewModel.types()}
          >
            Activities take hours for equipment only.
          </.input>
          <.input
            :if={EquipmentItemFormViewModel.status_changes?(@item)}
            field={@form[:status]}
            type="select"
            label="Status"
            options={EquipmentItemFormViewModel.statuses()}
          />
          <.input
            field={@form[:d4h_kind_id]}
            type="select"
            label="Category"
            prompt=""
            options={@categories}
          >
            <span :if={@categories == []} id="equipment-item-no-categories">
              Add a category in
              <.a navigate={~p"/teams/#{@current_team}/equipment/settings/categories"}>Equipment settings</.a>
              first.
            </span>
          </.input>
        <% else %>
          <.input
            field={@form[:d4h_kind_id]}
            type="select"
            label="Category"
            prompt=""
            options={@categories}
          >
            Its type and costs come from the category, as in {@service_name}.
          </.input>
        <% end %>
        <div class="grid md:grid-cols-2 gap-x-6">
          <.input
            field={@form[:brand]}
            type="combobox"
            label="Brand (optional)"
            options={EquipmentItemFormViewModel.brands(@items)}
            free_text
          />
          <.input
            field={@form[:model]}
            type="combobox"
            label="Model (optional)"
            options={EquipmentItemFormViewModel.models(@items, @form[:brand].value)}
            free_text
          />
        </div>
        <.input field={@form[:place]} type="select" label="Where it is" options={@places} />
        <.input :if={@form[:place].value == "new"} field={@form[:new_place]} label="New place">
          Such as the hall or the yard.
        </.input>
        <div class="grid md:grid-cols-2 gap-x-6">
          <.input field={@form[:barcode]} label="Barcode (optional)" />
          <.input field={@form[:serial]} label="Serial number (optional)" />
        </div>
        <.input field={@form[:expires_on]} type="date" label="Expires (optional)" />
        <.input field={@form[:notes]} type="textarea" label="Notes (optional)" />
      <% end %>
      <%= if !@records? and @item do %>
        <p id="equipment-item-elsewhere" class="hint">
          Name, type, place, brand, model, serial number, and expiry change in {@service_name}.
        </p>
        <.input
          :if={EquipmentItemFormViewModel.status_changes?(@item)}
          field={@form[:status]}
          type="select"
          label="Status"
          options={EquipmentItemFormViewModel.statuses()}
        />
        <.input field={@form[:barcode]} label="Barcode (optional)" />
        <.input field={@form[:notes]} type="textarea" label="Notes (optional)" />
      <% end %>
      <.form_actions>
        <.button variant={:success} phx-disable-with={if @item, do: "Saving…", else: "Adding…"}>
          {if @item, do: "Save item", else: "Add item"}
        </.button>
        <.button
          :if={!@item}
          id="equipment-item-save-another"
          name="another"
          value="true"
          phx-disable-with="Adding…"
        >
          Add and start another
        </.button>
        <.button
          id="equipment-item-cancel"
          navigate={
            if @item,
              do: ~p"/teams/#{@current_team}/equipment/#{@item.id}",
              else: ~p"/teams/#{@current_team}/equipment"
          }
        >
          Cancel
        </.button>
      </.form_actions>
    </.form>
    """
  end

  defp assign_choices(socket, team, item) do
    now = DateTime.utc_now()
    members = team.id |> Member.get_all() |> Enum.filter(&Member.current?(&1, now))
    items = EquipmentItem.get_all(team.id)

    assign(socket,
      items: items,
      places: EquipmentItemFormViewModel.places(items, members, item),
      categories: team |> EquipmentKind.get_all() |> Enum.map(&{&1.title, &1.d4h_kind_id})
    )
  end

  defp from_problem(_team, nil), do: nil

  defp from_problem(team, id) do
    case EquipmentProblem.get(team, id) do
      %EquipmentProblem{closed_at: nil} = problem ->
        if EquipmentProblem.kind(problem) == :not_in_d4h, do: problem

      _closed_or_none ->
        nil
    end
  end

  defp fill_in(form, nil), do: form

  defp fill_in(form, problem) do
    %{
      form
      | title: problem.found_title,
        place: "Equipment:#{problem.equipment_item.d4h_equipment_id}",
        barcode: problem.found_barcode,
        notes: if(problem.note != "", do: problem.note)
    }
  end

  defp from_check(%{check: %{member: %{name: name}}} = problem, team),
    do: "From #{name}’s check on #{found_day(problem, team)}"

  defp from_check(problem, team), do: "From a check on #{found_day(problem, team)}"

  defp found_day(problem, team) do
    today = Service.Period.today(DateTime.utc_now(), team.timezone)

    problem.inserted_at
    |> Service.Period.today(team.timezone)
    |> Service.Format.day_in_year(today)
  end

  defp page_title(nil, :new), do: "Add item"
  defp page_title(item, :edit), do: "Change #{item.title}"

  defp breadcrumb(:new), do: "Add item"
  defp breadcrumb(:edit), do: "Change"

  def handle_event("validate", %{"form" => params}, socket) do
    %{current_team: team, item: item, form_data: form} = socket.assigns

    changeset =
      team |> SaveEquipmentItem.changeset(item, form, params) |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"form" => params} = submit, socket) do
    %{current_team: team, current_user: user, item: item, problem: problem} = socket.assigns

    case SaveEquipmentItem.call(team, item, params, user, DateTime.utc_now(), closes: problem) do
      {:ok, saved} -> {:noreply, saved(socket, saved, params, is_map_key(submit, "another"))}
      {:error, %Ecto.Changeset{} = changeset} -> {:noreply, assign_form(socket, changeset)}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  defp saved(%{assigns: %{item: nil}} = socket, _saved, params, true = _another),
    do: start_another(socket, params)

  defp saved(socket, saved, params, _another) do
    %{current_team: team, item: item} = socket.assigns

    socket
    |> put_flash(:info, "Saved #{params["title"] || item.title}.")
    |> push_navigate(to: saved_path(team, saved))
  end

  defp saved_path(team, nil), do: ~p"/teams/#{team}/equipment"
  defp saved_path(team, saved), do: ~p"/teams/#{team}/equipment/#{saved.id}"

  # The next form comes from what was submitted, never the saved item, which the copy may
  # not have yet and which has no "A new place…" (#1193).
  defp start_another(socket, params) do
    %{form_data: form, service: service} = socket.assigns
    {:ok, values} = EquipmentItemFormViewModel.validate(form, params, service)
    next = EquipmentItemFormViewModel.next(values)

    socket
    |> put_flash(:info, "Added #{values.title}. Add the next one.")
    |> assign(form_data: next, problem: nil)
    |> assign_form(EquipmentItemFormViewModel.changeset(next, %{}, service))
    |> push_event("focus-field", %{id: "form_barcode"})
  end

  defp assign_form(socket, changeset), do: assign(socket, :form, to_form(changeset, as: "form"))
end
