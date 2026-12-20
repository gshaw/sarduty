defmodule Web.EquipmentBatchCategoriesLive do
  use Web, :live_view_app_layout

  import Web.Components.EquipmentBatch, only: [items: 1]

  alias App.Adapter.D4H
  alias App.Operation.SaveEquipmentBatchCategories
  alias App.Operation.SaveEquipmentBatchItem
  alias App.Operation.SendEquipmentBatch
  alias App.ViewData.EquipmentBatchCategoryRows
  alias App.ViewData.EquipmentBatchTree
  alias App.ViewModel.EquipmentBatchCategoryFormViewModel
  alias App.ViewModel.EquipmentItemFormViewModel
  alias Web.BatchPages

  # Choose categories (#1224): a team admin matches a batch's items to categories, adds
  # one D4H doesn't have, and counts supplies, while the crew goes on scanning. The rows
  # are those the page opened with, so what saves is what was reviewed; items added since
  # show when asked for, or after a save.
  def mount(%{"batch_id" => batch_id}, _session, socket) do
    socket = BatchPages.open(socket, batch_id, :admin)

    if socket.assigns.can_change?,
      do:
        {:ok,
         socket
         |> assign(
           page_title: "Choose categories",
           picks: %{},
           counts: %{},
           errors: %{},
           adding: nil,
           groups: nil
         )
         |> load_rows()},
      else: {:ok, push_navigate(socket, to: results_path(socket))}
  end

  defp results_path(%{assigns: %{current_team: team, batch: batch}}),
    do: BatchPages.results_path(team, batch)

  # The rows as they are now. What was picked stays for a row nobody changed.
  defp load_rows(%{assigns: %{tree: tree, picks: picks, counts: counts}} = socket) do
    before = MapSet.new(socket.assigns[:rows] || [], &versions/1)
    rows = EquipmentBatchCategoryRows.rows(tree)
    same = Enum.filter(rows, &(versions(&1) in before))
    picks = Map.take(picks, Enum.map(same, & &1.key))
    counts = Map.take(counts, for(row <- same, draft <- row.drafts, do: draft.id))
    assign(socket, rows: rows, picks: picks, counts: counts, errors: %{})
  end

  defp versions(row), do: Enum.map(row.drafts, &{&1.id, &1.version})

  defp newer?(tree, rows) do
    now = EquipmentBatchCategoryRows.rows(tree)
    Enum.map(now, &versions/1) != Enum.map(rows, &versions/1)
  end

  def handle_event("validate", params, socket) do
    socket = take(socket, params)

    case Enum.find(socket.assigns.picks, &(elem(&1, 1) == "add")) do
      {key, _add} when socket.assigns.adding == nil -> {:noreply, start_adding(socket, key)}
      _picked -> {:noreply, socket}
    end
  end

  def handle_event("add-category", _params, socket), do: {:noreply, start_adding(socket, nil)}

  def handle_event("read-groups", _params, socket), do: {:noreply, read_groups(socket)}

  def handle_event("cancel-category", _params, socket),
    do: {:noreply, socket |> drop_adds() |> assign(adding: nil)}

  def handle_event("save-category", _params, %{assigns: %{adding: %{form: form}}} = socket) do
    %{current_team: team, who: who, batch: batch, groups: groups} = socket.assigns

    team
    |> SaveEquipmentBatchCategories.add(
      who,
      batch.id,
      form.params,
      known_groups(groups),
      DateTime.utc_now()
    )
    |> then(&{:noreply, added(socket, &1)})
  end

  def handle_event("save-category", _params, socket), do: {:noreply, socket}
  def handle_event("latest", _params, socket), do: {:noreply, load_rows(socket)}

  def handle_event("save", _params, %{assigns: %{adding: %{}}} = socket),
    do:
      {:noreply,
       put_flash(socket, :error, "Add the new category to the draft, or cancel it, first.")}

  def handle_event("save", params, socket) do
    socket = take(socket, params)
    %{current_team: team, who: who, batch: batch} = socket.assigns
    now = DateTime.utc_now()

    case SaveEquipmentBatchCategories.call(team, who, batch.id, choices(socket.assigns), now) do
      {:ok, _count} ->
        {:noreply,
         socket
         |> BatchPages.reload()
         |> assign(picks: %{}, counts: %{})
         |> load_rows()
         |> put_flash(:info, "Saved the categories.")}

      {:error, {:invalid, errors}} ->
        {:noreply, assign(socket, errors: errors)}

      {:error, reason} ->
        {:noreply, socket |> BatchPages.refused(reason) |> load_rows()}
    end
  end

  defp added(socket, {:ok, setup}) do
    picks = for {key, "add"} <- socket.assigns.picks, into: %{}, do: {key, "new:#{setup.id}"}

    socket
    |> BatchPages.reload()
    |> update(:picks, &Map.merge(&1, picks))
    |> assign(adding: nil)
    |> put_flash(:info, "Added #{setup.title} to this batch.")
  end

  defp added(socket, {:error, %Ecto.Changeset{} = changeset}),
    do: update(socket, :adding, &%{&1 | form: to_form(changeset, as: "new")})

  defp added(socket, {:error, reason}), do: BatchPages.refused(socket, reason)

  def handle_async(:groups, {:ok, result}, socket) do
    case result do
      {:ok, groups} -> {:noreply, assign(socket, groups: {:ok, groups})}
      {:error, error} -> {:noreply, assign(socket, groups: {:error, error_text(socket, error)})}
    end
  end

  def handle_async(:groups, {:exit, _reason}, socket),
    do: {:noreply, assign(socket, groups: {:error, "SAR Duty could not read the groups."})}

  defp error_text(socket, error), do: D4H.error_text(socket.assigns.current_team, error)

  defp take(socket, params) do
    picks =
      for %{key: key} <- socket.assigns.rows,
          value = params["categories"]["#{key}"],
          into: %{},
          do: {key, value}

    counts =
      for %{drafts: drafts} <- socket.assigns.rows,
          %{id: id} <- drafts,
          value = params["quantities"]["#{id}"],
          into: %{},
          do: {id, value}

    socket
    |> assign(picks: picks, errors: %{})
    |> update(:counts, &Map.merge(&1, counts))
    |> take_new(params["new"])
  end

  defp take_new(%{assigns: %{adding: %{} = adding, tree: tree}} = socket, %{} = new) do
    groups = known_groups(socket.assigns.groups)
    changeset = SaveEquipmentBatchCategories.changeset(tree, new, groups)
    form = to_form(Map.put(changeset, :action, :validate), as: "new")
    assign(socket, adding: %{adding | form: form})
  end

  defp take_new(socket, _none), do: socket

  defp start_adding(socket, key) do
    form = to_form(changeset(%{}), as: "new")
    socket = assign(socket, adding: %{key: key, form: form})
    if match?({:ok, _groups}, socket.assigns.groups), do: socket, else: read_groups(socket)
  end

  defp changeset(params) do
    EquipmentBatchCategoryFormViewModel.changeset(
      %EquipmentBatchCategoryFormViewModel{},
      params,
      %{categories: [], groups: []}
    )
  end

  # Groups aren't in the team's copy, so they're read when someone adds a category.
  defp read_groups(socket) do
    team = socket.assigns.current_team

    socket
    |> assign(groups: :reading)
    |> start_async(:groups, fn -> SendEquipmentBatch.read_groups(team) end)
  end

  defp known_groups({:ok, groups}), do: groups
  defp known_groups(_unread), do: []

  defp drop_adds(socket),
    do: update(socket, :picks, &Map.reject(&1, fn {_key, value} -> value == "add" end))

  # Every row the page showed, so one changed since stops the save.
  defp choices(%{rows: rows} = assigns) do
    counted = assigns |> supplies() |> MapSet.new(& &1.id)

    for row <- rows, draft <- row.drafts, into: %{} do
      params = %{"category" => pick(assigns, row)}

      params =
        if draft.id in counted,
          do: Map.put(params, "quantity", count(assigns, draft)),
          else: params

      {draft.id, {draft.version, params}}
    end
  end

  defp pick(%{picks: picks}, row), do: Map.get(picks, row.key, row.value)
  defp count(%{counts: counts}, draft), do: Map.get(counts, draft.id, "#{draft.quantity}")

  defp category(tree, value),
    do: EquipmentBatchTree.category(tree, SaveEquipmentBatchItem.category_fields(tree, value))

  # What can be counted: each item in a supply category, and one counted before it had one.
  defp supplies(%{rows: rows, tree: tree} = assigns) do
    for row <- rows,
        category = category(tree, pick(assigns, row)),
        draft <- row.drafts,
        (category && category.item_type == "supply") ||
          (category == nil and draft.quantity > 1),
        do: draft
  end

  defp type_label(nil), do: ""

  defp type_label(%{item_type: type}) do
    Enum.find_value(EquipmentItemFormViewModel.types(), "Other", fn {label, value} ->
      if value == type, do: label
    end)
  end

  defp options(tree) do
    added = for %{kind: :category} = setup <- tree.setups, do: {setup.title, "new:#{setup.id}"}
    kinds = Enum.map(tree.kinds, &{&1.title, "kind:#{&1.d4h_kind_id}"})
    Enum.concat([[{"Choose later", ""}], added, kinds, [{"Add a category…", "add"}]])
  end

  defp group_options(tree, groups) do
    added = for %{kind: :group} = setup <- tree.setups, do: {setup.title, "new:#{setup.id}"}

    own =
      groups
      |> SaveEquipmentBatchCategories.own_groups()
      |> Enum.map(&{&1.title, "d4h:#{&1.d4h_group_id}"})

    Enum.concat([added, own, [{"Add a group…", "add"}]])
  end

  defp new_categories(tree), do: Enum.filter(tree.setups, &(&1.kind == :category))

  defp group_title(tree, %{group_id: id}) when is_integer(id), do: tree.setups_by_id[id].title
  defp group_title(_tree, %{group_title: title}), do: title

  def render(assigns) do
    assigns = assign(assigns, supplies: supplies(assigns))

    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={~p"/teams/#{@current_team}/equipment"} />
      <:item label={@batch.name} path={BatchPages.start_path(@current_team, @batch)} />
      <:item label="Choose categories" />
    </.breadcrumbs>
    <h1 class="title">{@page_title}</h1>
    <p class="lead">
      Match similar items together. Change any item on its own before you send.
    </p>

    <p :if={newer?(@tree, @rows)} id="batch-newer" class="mb-4">
      The batch has changed since you opened this.
      <.a id="batch-latest" href="#" phx-click="latest">Show the latest</.a>
    </p>

    <form id="categories-form" phx-change="validate" phx-submit="save">
      <p :if={@rows == []} id="no-batch-items" class="mb-6">
        No items yet. Add the categories you need now, and the crew can choose them.
      </p>
      <.row_count count={length(@rows)} noun="rows" id="batch-categories-count" />
      <.table :if={@rows != []} id="batch-categories" rows={@rows} row_id={&"row-#{&1.key}"}>
        <:col :let={row} label="Draft items">{row.title}</:col>
        <:col :let={row} label="Items" align="right" class="w-px whitespace-nowrap">
          {Service.Format.number(length(row.drafts))}
        </:col>
        <:col :let={row} label="Category">
          <.input
            type="select"
            id={"category-#{row.key}"}
            name={"categories[#{row.key}]"}
            value={pick(assigns, row)}
            options={options(@tree)}
            aria-label={"Category for #{row.title}"}
            field_class="mb-0!"
          />
        </:col>
        <:col :let={row} label="Type" class="w-px whitespace-nowrap">
          {type_label(category(@tree, pick(assigns, row)))}
        </:col>
      </.table>

      <div class="grid items-start gap-x-12 gap-y-6 md:grid-cols-2 mt-6">
        <div>
          <section :if={new_categories(@tree) != []} id="batch-new-categories" class="mb-6">
            <h2 class="subheading">New in this batch</h2>
            <ul>
              <li :for={setup <- new_categories(@tree)} id={"new-category-#{setup.id}"}>
                {setup.title}
                <span class="hint">{type_label(setup)} · {group_title(@tree, setup)}</span>
              </li>
            </ul>
          </section>
          <p :if={!@adding} class="mb-6">
            <.button id="batch-add-category" type="button" phx-click="add-category">
              Add a category
            </.button>
          </p>
          <section :if={@adding} id="batch-add-category-form" class="mb-6">
            <h2 class="heading">Add a category</h2>
            <p class="hint mb-4">{@service} gets it when you send the batch.</p>
            <.input
              field={@adding.form[:title]}
              label="Name"
              autocomplete="off"
              phx-mounted={JS.focus()}
            />
            <.input
              field={@adding.form[:item_type]}
              type="select"
              label="Type"
              options={EquipmentItemFormViewModel.types()}
            />
            <%= case @groups do %>
              <% {:ok, groups} -> %>
                <.input
                  field={@adding.form[:group]}
                  type="select"
                  label={"Group in #{@service}"}
                  prompt=""
                  options={group_options(@tree, groups)}
                />
                <.input
                  :if={@adding.form[:group].value == "add"}
                  field={@adding.form[:new_group]}
                  label="New group"
                  autocomplete="off"
                />
              <% {:error, text} -> %>
                <div id="batch-groups-error" role="alert" class="mb-6">
                  <p class="text-danger-text mb-2">{text}</p>
                  <.button id="read-groups" type="button" size={:sm} phx-click="read-groups">
                    Try again
                  </.button>
                </div>
              <% _reading -> %>
                <p id="batch-groups-reading" class="mb-6">
                  <.spinner>Reading the groups…</.spinner>
                </p>
            <% end %>
            <div class="flex flex-wrap gap-2">
              <.button
                id="save-category"
                type="button"
                disabled={!match?({:ok, _groups}, @groups)}
                phx-click="save-category"
              >
                Add to draft
              </.button>
              <.button id="cancel-category" type="button" phx-click="cancel-category">
                Cancel
              </.button>
            </div>
          </section>
        </div>

        <section :if={@supplies != []} id="batch-supplies">
          <h2 class="heading">Count supplies together</h2>
          <p class="hint mb-4">
            A supply is 1 item with a quantity. Anything with its own label, serial number, or expiry gets its own item.
          </p>
          <.input
            :for={draft <- @supplies}
            type="text"
            id={"quantity-#{draft.id}"}
            name={"quantities[#{draft.id}]"}
            value={count(assigns, draft)}
            label={supply_label(@tree, draft)}
            inputmode="numeric"
            autocomplete="off"
            errors={List.wrap(@errors[draft.id])}
          />
        </section>
      </div>

      <p :if={@errors != %{}} id="categories-errors" role="alert" class="text-danger-text mb-2">
        Nothing was saved. Correct {items(map_size(@errors))} first.
      </p>
      <.form_actions>
        <.button :if={@rows != []} id="save-categories" variant={:success}>
          Save categories
        </.button>
        <.button id="back-to-batch" navigate={BatchPages.start_path(@current_team, @batch)}>
          Back to batch
        </.button>
        <.button
          :if={@rows != []}
          id="review-batch"
          navigate={BatchPages.review_path(@current_team, @batch)}
        >
          Review the batch
        </.button>
      </.form_actions>
    </form>
    """
  end

  defp supply_label(tree, draft) do
    case EquipmentBatchTree.parent(tree, {:draft, draft.id}) do
      nil -> draft.title
      place -> "#{draft.title} in #{EquipmentBatchTree.title(tree, place)}"
    end
  end
end
