defmodule Web.ChecklistFormLive do
  use Web, :live_view_app_layout

  alias App.Adapter.D4H
  alias App.Model.Checklist
  alias App.Model.Team
  alias App.Operation.SaveChecklist
  alias Web.CheckText

  # Add checklist and Change checklist (#407), for team admins. Lines and readings are
  # plain text, one a line. A checklist covers a category or a model, so an item added
  # later gets it too, or items picked by name, each added from its own box as on a
  # chore's Who did it. A contents checklist lists what D4H says is inside each item, so
  # its typed lines are optional. See docs/checklists.md.
  def mount(params, _session, socket) do
    team = socket.assigns.current_team
    if !Team.checklists?(team), do: raise(Web.Status.NotFound)

    checklist =
      case socket.assigns.live_action do
        :new -> %Checklist{team_id: team.id}
        :edit -> Checklist.find!(team, params["id"])
      end

    choices = SaveChecklist.choices(team)
    form_params = checklist |> SaveChecklist.form_params() |> ask_for(params)

    socket
    |> assign(
      page_title: if(checklist.id, do: "Change checklist", else: "Add checklist"),
      checklist: checklist,
      choices: choices,
      picked: Enum.filter(choices.items, &("#{&1.id}" in form_params["item_ids"]))
    )
    |> assign_form(form_params, nil)
    |> then(&{:ok, &1})
  end

  # `contents=true&items=1,2` is an equipment batch's Set up contents checks (#1224): the
  # items it added that hold others.
  defp ask_for(form_params, %{"contents" => "true", "items" => ids}) do
    Map.merge(form_params, %{
      "contents" => "true",
      "covers" => "items",
      "item_ids" => String.split(ids, ",")
    })
  end

  defp ask_for(form_params, _params), do: form_params

  defp assign_form(socket, params, action) do
    %{current_team: team, checklist: checklist, choices: choices} = socket.assigns

    names =
      team |> Checklist.get_all() |> Enum.reject(&(&1.id == checklist.id)) |> Enum.map(& &1.name)

    changeset =
      params
      |> Map.put("item_ids", Enum.map(socket.assigns.picked, &"#{&1.id}"))
      |> SaveChecklist.changeset(names, choices)
      |> Map.put(:action, action)

    assign(socket, form: to_form(changeset, as: "checklist"), params: params)
  end

  def handle_event("validate", %{"_target" => ["item-id"], "item-id" => id}, socket),
    do: add_item(socket, id)

  def handle_event("validate", %{"checklist" => params}, socket),
    do: {:noreply, assign_form(socket, params, :validate)}

  def handle_event("remove-item", %{"id" => id}, socket) do
    socket
    |> assign(picked: Enum.reject(socket.assigns.picked, &("#{&1.id}" == id)))
    |> assign_form(socket.assigns.params, socket.assigns.form.source.action)
    |> then(&{:noreply, &1})
  end

  def handle_event("save", %{"checklist" => params}, socket) do
    %{current_team: team, checklist: checklist, picked: picked} = socket.assigns
    params = Map.put(params, "item_ids", Enum.map(picked, &"#{&1.id}"))

    case SaveChecklist.call(team, checklist, params, DateTime.utc_now()) do
      {:ok, saved} ->
        {:noreply,
         socket
         |> put_flash(:info, if(checklist.id, do: "Checklist saved.", else: "Checklist added."))
         |> push_navigate(to: ~p"/teams/#{team}/checks/#{saved.id}")}

      {:error, %Ecto.Changeset{}} ->
        {:noreply, assign_form(socket, params, :validate)}
    end
  end

  defp add_item(socket, id) do
    %{choices: choices, picked: picked} = socket.assigns

    picked =
      case Enum.find(choices.items, &("#{&1.id}" == id)) do
        nil -> picked
        item -> if(item in picked, do: picked, else: Enum.concat(picked, [item]))
      end

    socket
    |> assign(picked: picked)
    |> assign_form(socket.assigns.params, socket.assigns.form.source.action)
    |> then(&{:noreply, &1})
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Checks" path={~p"/teams/#{@current_team}/checks"} />
      <:item
        :if={@checklist.id}
        label={@checklist.name}
        path={~p"/teams/#{@current_team}/checks/#{@checklist.id}"}
      />
      <:item label={@page_title} />
    </.breadcrumbs>
    <h1 class="title">{@page_title}</h1>

    <div class="measure">
      <.form for={@form} id="checklist-form" phx-change="validate" phx-submit="save">
        <.error_summary form={@form} />
        <.input field={@form[:name]} label="Name" />
        <.input
          field={@form[:contents]}
          type="checkbox"
          label={"List what #{D4H.service_name(@current_team)} says is inside"}
        >
          Each item it covers lists the items directly inside it, answered Here or Missing.
        </.input>
        <.input
          field={@form[:lines]}
          type="textarea"
          rows="10"
          label={if contents?(@form), do: "Lines (optional)", else: "Lines"}
        >
          One a line{if contents?(@form), do: ", after what's inside"}. Start a line with # for a heading.
        </.input>
        <.input field={@form[:readings]} type="textarea" rows="3" label="Readings (optional)">
          Numbers to write down, one a line. The last one shows as a hint.
        </.input>
        <.input
          field={@form[:covers]}
          type="radios"
          label="Covers"
          options={[{"A category", "kind"}, {"A model", "model"}, {"These items", "items"}]}
        />
        <.input
          :if={@form[:covers].value == "kind"}
          field={@form[:kind_id]}
          type="select"
          label="Category"
          prompt="Select a category"
          options={Enum.map(@choices.kinds, &{&1.title, &1.id})}
        >
          {later_hint(@choices.kinds, @form[:kind_id].value, :kind, @current_team)}
        </.input>
        <.input
          :if={@form[:covers].value == "model"}
          field={@form[:model_id]}
          type="select"
          label="Model"
          prompt="Select a model"
          options={Enum.map(@choices.models, &{&1.label, &1.id})}
        >
          {later_hint(@choices.models, @form[:model_id].value, :model, @current_team)}
        </.input>
        <.input
          :if={@form[:covers].value == "items"}
          type="combobox"
          name="item-id"
          id="checklist_item_pick"
          label="Items"
          value=""
          placeholder="Find an item"
          options={for item <- @choices.items, item not in @picked, do: {item.title, item.id}}
          errors={Enum.map(@form[:item_ids].errors, &translate_error/1)}
        >
          <:below>
            <ul id="checklist-items" class="mt-2">
              <li :for={item <- @picked} id={"picked-#{item.id}"} class="flex items-center gap-2 py-1">
                <span>{item.title}</span>
                <.button
                  id={"remove-item-#{item.id}"}
                  type="button"
                  size={:sm}
                  phx-click="remove-item"
                  phx-value-id={item.id}
                >
                  Remove
                </.button>
              </li>
            </ul>
          </:below>
        </.input>
        <.input
          field={@form[:how_often]}
          type="select"
          label="How often"
          options={Checklist.how_often_options()}
        />
        <.input
          field={@form[:who]}
          type="select"
          label="Who"
          options={[{"Everyone", "everyone"} | Enum.map(@choices.groups, &{&1.title, &1.id})]}
        >
          They see it in For you to do when it's due. Anyone on the team can run it.
        </.input>
      </.form>

      <.form_actions>
        <.button
          id="checklist-save"
          form="checklist-form"
          variant={:success}
          phx-disable-with="Saving…"
        >
          {if @checklist.id, do: "Save checklist", else: "Add checklist"}
        </.button>
        <.button
          id="checklist-cancel"
          navigate={
            if @checklist.id,
              do: ~p"/teams/#{@current_team}/checks/#{@checklist.id}",
              else: ~p"/teams/#{@current_team}/checks"
          }
        >
          Cancel
        </.button>
      </.form_actions>
    </div>
    """
  end

  defp contents?(form), do: form[:contents].value in [true, "true"]

  defp later_hint(options, id, covers, team) do
    with %{} = picked <- Enum.find(options, &("#{&1.id}" == "#{id}")) do
      checklist =
        case covers do
          :kind ->
            %Checklist{team_id: team.id, covers: :kind, d4h_kind_id: picked.d4h_kind_id}

          :model ->
            %Checklist{team_id: team.id, covers: :model, d4h_model_id: picked.d4h_model_id}
        end

      name = if covers == :kind, do: picked.title, else: picked.label

      "#{checklist |> Checklist.covered_items() |> CheckText.covers()} now, and any #{name} added later."
    end
  end
end
