defmodule Web.EquipmentModelLive do
  use Web, {:live_view_app_layout, access: :team, view_events: ["files-choices"]}

  import Web.Components.Equipment
  import Web.Components.Files

  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentKind
  alias App.Model.EquipmentModel
  alias App.Model.RecordFile
  alias App.Model.Team
  alias App.Operation.AddFiles
  alias App.Operation.ChangeEquipmentModel
  alias App.ViewData.EquipmentList
  alias App.ViewData.FilesTab
  alias Web.Components.Reply

  # An equipment model, /teams/:subdomain/equipment/models/:id, in two tabs: its items,
  # and Files, such as a manual, which show on every item of it. A model no item has has a
  # page too, so its manual can go on before the first one does. Members open it from an
  # item or a link and see every member's files, but no Add files and no Actions, and its
  # trail leaves out Equipment settings for them, as a brand's page does (#1250). With
  # Files off, Items is the only tab.
  def mount(%{"id" => id}, _session, socket) do
    %{current_team: team, team_admin?: team_admin?} = socket.assigns
    tab = socket.assigns.live_action
    files? = RecordFile.on?(team)
    now = DateTime.utc_now()
    if tab == :files and !files?, do: raise(Web.Status.NotFound)

    if connected?(socket), do: Phoenix.PubSub.subscribe(App.PubSub, Team.topic(team.id))

    {:ok,
     socket
     |> assign(
       now: now,
       tab: tab,
       files?: files?,
       who: %{
         user: socket.assigns.current_user,
         member: Reply.replier(socket.assigns, now),
         team_admin?: team_admin?
       }
     )
     |> load(EquipmentModel.find!(team, id))}
  end

  defp load(socket, model) do
    %{current_team: team, who: who, tab: tab} = socket.assigns
    brand = EquipmentBrand.for_model(model)
    name = EquipmentItem.model_label(%{brand: brand && brand.title, model: model.title})
    items = EquipmentItem.get_all(team.id)

    item_rows =
      items
      |> EquipmentList.rows()
      |> Enum.filter(&(&1.item.d4h_model_id == model.d4h_model_id))

    assign(socket,
      page_title: if(tab == :files, do: "#{name} · Files", else: name),
      name: name,
      model: model,
      brand: brand,
      item_rows: item_rows,
      categories: categories(item_rows, team),
      delete_blocker: ChangeEquipmentModel.delete_blocker(model, %{items: items}),
      may_add_files?: AddFiles.may_add?(team, model, who)
    )
  end

  def handle_params(params, _uri, socket),
    do: {:noreply, socket |> assign(page_params: params) |> load_files()}

  defp load_files(socket) do
    %{model: model, files?: files?, tab: tab} = socket.assigns

    socket =
      assign(socket,
        file_count: RecordFile.count_on(model),
        photo: files? && RecordFile.model_photo(model)
      )

    if tab == :files, do: list_files(socket), else: socket
  end

  defp list_files(socket) do
    %{current_team: team, current_user: user, model: model, who: who, now: now} = socket.assigns
    files = RecordFile.checking_on(model, user) ++ RecordFile.for_model(model, who)
    added_by = added_by(files, team, now)
    options = FilesTab.options(socket.assigns.page_params, who.team_admin?)

    assign(socket,
      files: files,
      files_added_by: added_by,
      files_options: options,
      files_shown: FilesTab.shown(files, options, %{by: &added_by[&1.id]})
    )
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={~p"/teams/#{@current_team}/equipment"} />
      <:item
        :if={@team_admin?}
        label="Equipment settings"
        path={~p"/teams/#{@current_team}/equipment/settings"}
      />
      <:item :if={@brand} label={@brand.title} path={brand_path(@current_team, @brand)} />
      <:item label={@model.title} />
    </.breadcrumbs>
    <.record_head id="model" title={@name} photo={@photo} team={@current_team} on={on(@model)} />

    <div class="content-wrapper">
      <aside class="content-1/3">
        <dl :if={@brand || @categories != []} id="model-details">
          <div :if={@brand}>
            <dt>Brand</dt>
            <dd id="model-brand">
              <.a navigate={brand_path(@current_team, @brand)}>{@brand.title}</.a>
            </dd>
          </div>
          <div :if={@categories != []}>
            <dt>Category</dt>
            <dd id="model-category">
              <span :for={{{title, category}, index} <- Enum.with_index(@categories)}>{if index > 0,
                do: ", "}<.category_link title={title} category={category} team={@current_team} /></span>
            </dd>
          </div>
        </dl>
        <dl :if={@team_admin? && !@model.organization_owned}>
          <dt>Actions</dt>
          <dd>
            <ul id="model-actions" class="action-list">
              <li>
                <.a
                  id="model-rename"
                  navigate={~p"/teams/#{@current_team}/equipment/models/#{@model.id}/edit"}
                >Rename model</.a>
              </li>
              <li>
                <.a
                  id="model-delete"
                  href="#"
                  phx-click="delete"
                  phx-disable-with="Deleting…"
                  {if @delete_blocker, do: [], else: Web.DeleteConfirm.model(@model, @file_count)}
                >Delete model</.a>
              </li>
            </ul>
          </dd>
        </dl>
      </aside>
      <main class="content-2/3">
        <.tabs label="Model">
          <:tab
            navigate={~p"/teams/#{@current_team}/equipment/models/#{@model.id}"}
            current={@tab == :items}
          >
            Items
          </:tab>
          <:tab
            :if={@files?}
            navigate={tab_path(@current_team, on(@model))}
            current={@tab == :files}
          >
            Files
          </:tab>
        </.tabs>
        <.live_component
          :if={@tab == :files}
          module={Web.Components.FilesTab}
          id="model-files-tab"
          team={@current_team}
          record={@model}
          model_items={{@name, length(@item_rows)}}
          who={@who}
          viewing_as={@viewing_as}
          may_add?={@may_add_files?}
          noun="model"
          files={@files}
          shown={@files_shown}
          options={@files_options}
          added_by={@files_added_by}
          for_labels={nil}
        />

        <section :if={@tab == :items} id="model-items">
          <h2 class="sr-only">Items</h2>
          <.items_table
            :if={@item_rows != []}
            id="items"
            rows={@item_rows}
            team={@current_team}
            model={false}
          />
          <p :if={@item_rows == []} class="hint">No items have this model.</p>
        </section>
      </main>
    </div>
    """
  end

  # An item has a category, not its model, so a model's items can differ. Each is its
  # name with the team's copy of it, which a category's page needs.
  defp categories(item_rows, team) do
    kinds = team |> EquipmentKind.get_all() |> Map.new(&{&1.d4h_kind_id, &1})

    item_rows
    |> Enum.map(& &1.item)
    |> Enum.reject(&(&1.kind in [nil, ""]))
    |> Enum.uniq_by(& &1.kind)
    |> Enum.map(&{&1.kind, kinds[&1.d4h_kind_id]})
    |> Enum.sort_by(&elem(&1, 0))
  end

  defp brand_path(team, nil), do: ~p"/teams/#{team}/equipment/settings"
  defp brand_path(team, brand), do: ~p"/teams/#{team}/equipment/brands/#{brand.id}"

  def handle_event("files-choices", %{"files" => choices} = params, socket) do
    %{current_team: team, model: model, files_options: options} = socket.assigns
    changes = FilesTab.changes(choices, params["_target"])

    {:noreply,
     push_patch(socket, to: tab_path(team, on(model), FilesTab.query(options, changes)))}
  end

  def handle_event("delete", _params, socket) do
    %{current_team: team, current_user: user, model: model, brand: brand} = socket.assigns

    case ChangeEquipmentModel.delete(team, model, user, DateTime.utc_now()) do
      :ok ->
        {:noreply,
         socket
         |> put_flash(:info, "Deleted #{model.title}.")
         |> push_navigate(to: brand_path(team, brand))}

      {:error, text} ->
        {:noreply, socket |> reload() |> put_flash(:error, text)}
    end
  end

  # A failed delete reads the model again, so the page shows what's there now.
  defp reload(socket) do
    %{current_team: team, model: model, brand: brand} = socket.assigns

    case EquipmentModel.get_by_d4h_id(team, model.d4h_model_id) do
      nil -> push_navigate(socket, to: brand_path(team, brand))
      model -> load(socket, model)
    end
  end

  # Web.Components.FilesTab's: what it refused or left out, and a batch it added.
  def handle_info({:files_flash, kind, text}, socket),
    do: {:noreply, put_flash(socket, kind, text)}

  def handle_info(:files_added, socket), do: {:noreply, load_files(socket)}

  def handle_info({:item_files_changed, nil, id}, %{assigns: %{model: %{id: id}}} = socket),
    do: {:noreply, load_files(socket)}

  def handle_info(_team_message, socket), do: {:noreply, socket}
end
