defmodule Web.EquipmentBrandLive do
  use Web, :live_view_app_layout

  import Web.Components.Equipment

  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentModel
  alias App.Model.RecordFile
  alias App.Operation.ChangeEquipmentBrand
  alias App.Operation.ChangeEquipmentModel
  alias App.ViewData.EquipmentList
  alias App.ViewData.EquipmentSettings

  def mount(%{"id" => id}, _session, socket) do
    team = socket.assigns.current_team
    {:ok, load(socket, EquipmentBrand.find!(team, id))}
  end

  defp load(socket, brand) do
    lists = EquipmentSettings.lists(socket.assigns.current_team)
    items = brand |> EquipmentSettings.brand_items(lists.items) |> MapSet.new(& &1.id)

    assign(socket,
      page_title: brand.title,
      brand: brand,
      row: EquipmentSettings.brand_row(brand, lists),
      item_rows:
        lists.items
        |> EquipmentList.rows()
        |> Enum.filter(&MapSet.member?(items, &1.item.id)),
      delete_blocker: ChangeEquipmentBrand.delete_blocker(brand, lists),
      model_files: RecordFile.counts_on_models(brand.team_id)
    )
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={~p"/teams/#{@current_team}/equipment"} />
      <:item label="Equipment settings" path={~p"/teams/#{@current_team}/equipment/settings"} />
      <:item label={@brand.title} />
    </.breadcrumbs>
    <h1 class="title">{@brand.title}</h1>

    <div class="content-wrapper">
      <aside class="content-1/3">
        <dl id="brand-details">
          <dt>Items</dt>
          <dd id="brand-count">{Service.Format.number(@row.count)}</dd>
        </dl>
        <dl :if={!@brand.organization_owned}>
          <dt>Actions</dt>
          <dd>
            <ul id="brand-actions" class="action-list">
              <li>
                <.a
                  id="brand-rename"
                  navigate={~p"/teams/#{@current_team}/equipment/brands/#{@brand.id}/edit"}
                >Rename brand</.a>
              </li>
              <li :if={@delete_blocker == nil}>
                <.a
                  id="brand-delete"
                  href="#"
                  phx-click="delete"
                  phx-disable-with="Deleting…"
                  {Web.DeleteConfirm.brand(@brand)}
                >Delete brand</.a>
              </li>
              <li :if={@delete_blocker == :in_use} id="brand-delete-blocked" class="text-text-muted">
                Delete brand: only with no items
              </li>
            </ul>
          </dd>
        </dl>
      </aside>
      <main class="content-2/3">
        <section id="brand-models" class="mb-8">
          <h2 class="heading">Models</h2>
          <.row_count count={length(@row.models)} noun="models" id="models-count" />
          <.table
            :if={@row.models != []}
            id="models"
            rows={@row.models}
            row_id={&"model-#{&1.model.id}"}
            class="table-striped"
          >
            <:col :let={entry} label="Model">{entry.model.title}</:col>
            <:col :let={entry} label="Items" align="right" class="w-px whitespace-nowrap">
              <.badge :if={entry.count == 0}>Unused</.badge>
              <span :if={entry.count > 0}>{Service.Format.number(entry.count)}</span>
            </:col>
            <:col :let={entry} label="" class="w-px whitespace-nowrap">
              <span :if={!entry.model.organization_owned} class="inline-flex gap-3">
                <.a
                  id={"model-#{entry.model.id}-rename"}
                  aria-label={"Rename #{entry.model.title}"}
                  navigate={~p"/teams/#{@current_team}/equipment/models/#{entry.model.id}/edit"}
                >Rename</.a>
                <.a
                  :if={entry.count == 0}
                  id={"model-#{entry.model.id}-delete"}
                  aria-label={"Delete #{entry.model.title}"}
                  href="#"
                  phx-click="delete-model"
                  phx-value-id={entry.model.id}
                  phx-disable-with="Deleting…"
                  {Web.DeleteConfirm.model(entry.model, Map.get(@model_files, entry.model.id, 0))}
                >Delete</.a>
              </span>
            </:col>
          </.table>
          <p :if={@row.models == []} class="hint">No models of this brand.</p>
        </section>

        <section id="brand-items">
          <h2 class="heading">Items</h2>
          <.items_table :if={@item_rows != []} id="items" rows={@item_rows} team={@current_team} />
          <p :if={@item_rows == []} class="hint">No items have this brand.</p>
        </section>
      </main>
    </div>
    """
  end

  def handle_event("delete", _params, socket) do
    %{current_team: team, current_user: user, brand: brand} = socket.assigns

    case ChangeEquipmentBrand.delete(team, brand, user, DateTime.utc_now()) do
      :ok ->
        {:noreply,
         socket
         |> put_flash(:info, "Deleted #{brand.title}.")
         |> push_navigate(to: ~p"/teams/#{team}/equipment/settings")}

      {:error, text} ->
        {:noreply, socket |> reload() |> put_flash(:error, text)}
    end
  end

  def handle_event("delete-model", %{"id" => id}, socket) do
    %{current_team: team, current_user: user} = socket.assigns
    model = EquipmentModel.find!(team, id)

    case ChangeEquipmentModel.delete(team, model, user, DateTime.utc_now()) do
      :ok -> {:noreply, socket |> reload() |> put_flash(:info, "Deleted #{model.title}.")}
      {:error, text} -> {:noreply, socket |> reload() |> put_flash(:error, text)}
    end
  end

  # A failed delete may have applied its first writes, so the page shows what's there now.
  defp reload(socket) do
    team = socket.assigns.current_team

    case EquipmentBrand.get_by_d4h_id(team, socket.assigns.brand.d4h_brand_id) do
      nil -> push_navigate(socket, to: ~p"/teams/#{team}/equipment/settings")
      brand -> load(socket, brand)
    end
  end
end
