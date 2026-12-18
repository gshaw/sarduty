defmodule Web.EquipmentBatchNewLive do
  use Web, :live_view_app_layout

  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchMember
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentPlace
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.StartEquipmentBatch
  alias App.ViewModel.EquipmentBatchStartFormViewModel
  alias Web.BatchPages

  # Add batch (#1224), /teams/:subdomain/equipment/batches/new: a name, where the batch
  # starts, and the members who add to it. Nothing is kept until Start batch, or Choose
  # categories, which starts it too and opens its categories.
  def mount(_params, _session, socket) do
    team = socket.assigns.current_team
    if !EquipmentBatch.on?(team), do: raise(Web.Status.NotFound)
    members = EquipmentBatchMember.candidates(team, DateTime.utc_now())
    starts = team |> EquipmentPlace.get_all() |> starts(team)
    changeset = StartEquipmentBatch.changeset(team, %{})

    {:ok,
     socket
     |> assign(
       page_title: "Add batch",
       members: members,
       asked: MapSet.new(),
       choosing?: false,
       starts: starts
     )
     |> assign_form(changeset)}
  end

  defp starts(places, team),
    do: EquipmentBatchStartFormViewModel.starts(places, EquipmentItem.get_all(team.id))

  def handle_event("validate", %{"form" => params}, socket) do
    changeset = StartEquipmentBatch.changeset(socket.assigns.current_team, params)

    {:noreply,
     socket |> take_members(params) |> assign_form(Map.put(changeset, :action, :validate))}
  end

  def handle_event("more-members", _params, socket),
    do: {:noreply, assign(socket, choosing?: true)}

  def handle_event("add-place", _params, socket) do
    params = Map.merge(socket.assigns.form.params, %{"start" => "new"})
    changeset = StartEquipmentBatch.changeset(socket.assigns.current_team, params)

    {:noreply,
     socket |> assign_form(changeset) |> push_event("focus-field", %{id: "form_new_place"})}
  end

  def handle_event("start", %{"form" => params} = submit, socket) do
    socket = take_members(socket, params)
    %{current_team: team, current_user: user, asked: asked} = socket.assigns
    who = %{user: user, member: nil, team_admin?: true, viewing_as: nil}
    now = DateTime.utc_now()

    case StartEquipmentBatch.call(team, who, params, MapSet.to_list(asked), now) do
      {:ok, batch} ->
        {:noreply, push_navigate(socket, to: started_path(team, batch, submit))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_form(socket, changeset)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, ChangeEquipmentBatch.error_text(reason))}
    end
  end

  defp started_path(team, batch, %{"categories" => _clicked}),
    do: BatchPages.categories_path(team, batch)

  defp started_path(team, batch, _start), do: BatchPages.start_path(team, batch)

  defp take_members(socket, params) do
    checked = Map.get(params, "members", %{})

    asked =
      for %{id: id} <- socket.assigns.members,
          checked[to_string(id)] == "true",
          into: MapSet.new(),
          do: id

    assign(socket, asked: asked)
  end

  defp assign_form(socket, changeset), do: assign(socket, form: to_form(changeset, as: "form"))

  @shown 8

  defp shown(%{members: members, choosing?: choosing?, asked: asked}) do
    if choosing? or length(members) <= @shown,
      do: members,
      else: Enum.filter(members, &(&1.id in asked))
  end

  def render(assigns) do
    assigns = assign(assigns, shown: shown(assigns))

    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={~p"/teams/#{@current_team}/equipment"} />
      <:item label="Add batch" />
    </.breadcrumbs>
    <h1 class="title">{@page_title}</h1>
    <p class="lead">Start with a truck or a room. Review the list before you send it.</p>

    <.form for={@form} id="batch-form" phx-change="validate" phx-submit="start">
      <.error_summary form={@form} />
      <div class="grid items-start gap-x-12 gap-y-6 md:grid-cols-2">
        <div>
          <section id="batch-start" class="mb-6">
            <h2 class="heading">Where to start</h2>
            <.input field={@form[:name]} label="Batch name" autocomplete="off" />
            <.input
              field={@form[:start]}
              type="select"
              label="Where it is"
              prompt=""
              options={@starts}
            >
              A place, or an item this team has already.
            </.input>
            <.input
              :if={@form[:start].value == "new"}
              field={@form[:new_place]}
              label="New place"
              autocomplete="off"
            >
              Such as the hall or the yard. It is added when you send the batch.
            </.input>
            <p :if={@form[:start].value != "new"}>
              <.a id="batch-add-place" href="#" phx-click="add-place">Add a place</.a>
            </p>
          </section>

          <section id="batch-members">
            <h2 class="heading">Who can add items</h2>
            <p :if={@members == []} id="batch-no-members" class="mb-2">
              {if @current_team.member_logins,
                do: "No member can log in yet, so you add items on your own.",
                else: "Member logins are off, so you add items on your own."}
            </p>
            <fieldset :if={@shown != []} class="mb-2">
              <legend class="sr-only">Members</legend>
              <.input
                :for={member <- @shown}
                type="checkbox"
                id={"batch-member-#{member.id}"}
                name={"form[members][#{member.id}]"}
                checked={member.id in @asked}
                label={member.name}
              />
            </fieldset>
            <p :if={length(@shown) < length(@members)} class="mb-2">
              <.a id="batch-more-members" href="#" phx-click="more-members">Choose more members</.a>
            </p>
            <p class="hint">Only a team admin can send the batch.</p>
          </section>

          <%!-- Before Choose categories, so Enter in a box starts the batch. --%>
          <.form_actions>
            <.button id="batch-start-button" variant={:primary}>Start batch</.button>
            <.button id="batch-cancel" navigate={~p"/teams/#{@current_team}/equipment"}>
              Cancel
            </.button>
          </.form_actions>
        </div>

        <div>
          <section id="batch-labels" class="mb-6">
            <h2 class="heading">Labels</h2>
            <p>Use your own barcodes or print a sheet. Stick a label on each item as you go.</p>
            <p class="mt-2">
              <.a id="batch-print-labels" navigate={~p"/teams/#{@current_team}/equipment/labels"}>Print labels</.a>
            </p>
          </section>
          <section id="batch-categories">
            <h2 class="heading">Categories</h2>
            <p>Start with the categories your team has. Fill in missing ones before sending.</p>
            <div class="mt-2">
              <.button id="batch-choose-categories" name="categories" value="true" size={:sm}>
                Choose categories
              </.button>
            </div>
            <p class="hint mt-2">This starts the batch.</p>
          </section>
        </div>
      </div>
    </.form>
    """
  end
end
