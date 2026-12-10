defmodule Web.EquipmentItemLive do
  use Web, :live_view_app_layout

  import Ecto.Query
  import Web.Components.ChangeHistory
  import Web.Components.CustomFields

  alias App.Adapter.D4H
  alias App.Model.CustomField
  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentRetiredReason
  alias App.Model.EquipmentUsage
  alias App.Operation.RetireEquipmentItem
  alias App.Operation.SaveEquipmentItem
  alias App.Repo
  alias App.ViewData.ChangeHistory
  alias App.ViewData.EquipmentList

  def mount(%{"id" => id}, _session, socket) do
    team = socket.assigns.current_team
    item = team |> EquipmentItem.find!(id) |> Repo.preload(:member)
    items = EquipmentItem.get_all(team.id)
    row = items |> EquipmentList.rows() |> Enum.find(&(&1.item.id == item.id))

    tab = socket.assigns.live_action
    fields = CustomField.get_all(team.id, "equipment")

    socket =
      assign(socket,
        page_title: page_title(item, tab),
        tab: tab,
        item: item,
        entries: if(tab == :history, do: ChangeHistory.for_equipment_item(team, item), else: []),
        row: row,
        reason: EquipmentRetiredReason.get_by_d4h_id(team, item.d4h_retired_reason_id),
        brand: item.d4h_brand_id && EquipmentBrand.get_by_d4h_id(team, item.d4h_brand_id),
        contents: Enum.filter(items, &(&1.d4h_container_id == item.d4h_equipment_id)),
        usages: EquipmentUsage.for_item(item),
        templates: templates_with(item),
        fields?: fields != [],
        field_rows: CustomField.rows(fields, item.custom_values, team.timezone, restricted: true)
      )

    {:ok, socket}
  end

  defp page_title(item, :activities), do: item.title
  defp page_title(item, :fields), do: "#{item.title} · Fields"
  defp page_title(item, :history), do: "#{item.title} · History"

  def handle_event("delete", _params, socket) do
    %{current_team: team, current_user: user, item: item} = socket.assigns

    case SaveEquipmentItem.delete(team, item, user, DateTime.utc_now()) do
      :ok ->
        {:noreply,
         socket
         |> put_flash(:info, "Deleted #{item.title}.")
         |> push_navigate(to: ~p"/teams/#{team}/equipment")}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("return", _params, socket) do
    %{current_team: team, current_user: user, item: item} = socket.assigns

    case RetireEquipmentItem.return(team, item, user, DateTime.utc_now()) do
      {:ok, _item} ->
        {:noreply,
         socket
         |> put_flash(:info, "Returned #{item.title} to service.")
         |> push_navigate(to: ~p"/teams/#{team}/equipment/#{item.id}")}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}
    end
  end

  defp templates_with(item) do
    App.Model.Template
    |> join(:inner, [k], ki in assoc(k, :template_items))
    |> where([k, ki], k.team_id == ^item.team_id and ki.equipment_item_id == ^item.id)
    |> order_by([k], asc: k.title)
    |> Repo.all()
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={~p"/teams/#{@current_team}/equipment"} />
      <:item label={@item.title} />
    </.breadcrumbs>
    <h1 class="title">{@item.title}</h1>

    <div class="content-wrapper">
      <aside class="content-1/3">
        <dl id="item-details">
          <dt>Status</dt>
          <dd>
            {EquipmentItem.status_label(@item.status)}
          </dd>
          <dt>Where</dt>
          <dd id="item-where">{EquipmentList.where(@row)}</dd>
          <div :if={@item.status == "retired" && @item.retired_at}>
            <dt>Retired on</dt>
            <dd id="item-retired-on">
              {Service.Format.date_long(@item.retired_at, @current_team.timezone)}
            </dd>
          </div>
          <div :if={@item.status == "retired" && @reason}>
            <dt>Reason</dt>
            <dd id="item-retired-reason">{@reason.title}</dd>
          </div>
          <div :if={@item.kind}>
            <dt>Category</dt>
            <dd>{@item.kind}</dd>
          </div>
          <div :if={@item.brand}>
            <dt>Brand</dt>
            <dd id="item-brand">
              <.a :if={@brand} navigate={~p"/teams/#{@current_team}/equipment/brands/#{@brand.id}"}>{@item.brand}</.a>
              <span :if={!@brand}>{@item.brand}</span>
            </dd>
          </div>
          <div :if={@item.model}>
            <dt>Model</dt>
            <dd id="item-model">
              <.a :if={@brand} navigate={~p"/teams/#{@current_team}/equipment/brands/#{@brand.id}"}>{@item.model}</.a>
              <span :if={!@brand}>{@item.model}</span>
            </dd>
          </div>
          <div :if={@item.barcode}>
            <dt>Barcode</dt>
            <dd>{@item.barcode}</dd>
          </div>
          <div :if={@item.serial}>
            <dt>Serial number</dt>
            <dd>{@item.serial}</dd>
          </div>
          <div :if={@item.notes}>
            <dt>Notes</dt>
            <dd id="item-notes" class="whitespace-pre-line">{@item.notes}</dd>
          </div>
          <div :if={@item.expires_at}>
            <dt>Expires</dt>
            <dd>{Service.Format.date_long(@item.expires_at, @current_team.timezone)}</dd>
          </div>
          <div :if={@templates != []}>
            <dt>Templates</dt>
            <dd>
              <ul>
                <li :for={template <- @templates}>
                  <.a navigate={~p"/teams/#{@current_team}/templates/#{template.id}"}>{template.title}</.a>
                </li>
              </ul>
            </dd>
          </div>
        </dl>
        <dl>
          <dt>Actions</dt>
          <dd>
            <ul id="item-actions" class="action-list">
              <li>
                <.a id="item-edit" navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}/edit"}>Change item</.a>
              </li>
              <li :if={@fields?}>
                <.a
                  id="item-actions-change-fields"
                  navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}/fields/edit"}
                >Change fields</.a>
              </li>
              <li :if={@item.status != "retired"}>
                <.a
                  id="item-retire"
                  navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}/retire"}
                >Retire item</.a>
              </li>
              <li :if={@item.status == "retired"}>
                <.a
                  id="item-return"
                  href="#"
                  phx-click="return"
                  phx-disable-with="Returning…"
                  data-confirm={"Return #{@item.title} to service? It comes back In service, with the team."}
                  data-confirm-button="Return to service"
                >Return to service</.a>
              </li>
              <li :if={!D4H.records?(@current_team)}>
                <.a external={true} href={D4H.equipment_url(@current_team, @item)}>Open in {@service}</.a>
              </li>
              <li>
                <.a
                  id="item-delete"
                  href="#"
                  phx-click="delete"
                  phx-disable-with="Deleting…"
                  {Web.DeleteConfirm.item(@item)}
                >Delete item</.a>
              </li>
            </ul>
          </dd>
        </dl>
      </aside>
      <main class="content-2/3">
        <section :if={@contents != []} id="item-contents" class="mb-8">
          <h2 class="heading">Inside it</h2>
          <.row_count count={length(@contents)} noun="items" />
          <ul>
            <li :for={item <- @contents}>
              <.a navigate={~p"/teams/#{@current_team}/equipment/#{item.id}"}>{item.title}</.a>
            </li>
          </ul>
        </section>

        <%!-- Fields only when the team has D4H equipment fields (#705). --%>
        <.tabs label="Item">
          <:tab
            navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}"}
            current={@tab == :activities}
          >
            Activities
          </:tab>
          <:tab
            :if={@fields? or @tab == :fields}
            navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}/fields"}
            current={@tab == :fields}
          >
            Fields
          </:tab>
          <:tab
            navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}/history"}
            current={@tab == :history}
          >
            History
          </:tab>
        </.tabs>
        <.custom_fields_table
          :if={@tab == :fields}
          id="item-fields"
          rows={@field_rows}
          fields_path={~p"/teams/#{@current_team}/settings/fields"}
        />
        <p :if={@tab == :fields and @fields?} class="action">
          <.a
            id="item-fields-change"
            navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}/fields/edit"}
          >Change fields</.a>
        </p>

        <section :if={@tab == :activities} id="item-activities">
          <h2 class="sr-only">Activities</h2>
          <.row_count count={length(@usages)} noun="activities" id="item-usages-count" />
          <.table :if={@usages != []} id="item-usages" rows={@usages} class="table-striped">
            <:col :let={usage} label="Activity">
              <.activity_cell activity={usage.activity} team={@current_team} />
            </:col>
            <:col :let={usage} label="Date" class="w-px whitespace-nowrap">
              <.date_cell activity={usage.activity} timezone={@current_team.timezone} />
            </:col>
            <:col :let={usage} label="Used" align="right" class="w-px whitespace-nowrap">
              {Web.ActivityEquipmentLive.amount(usage)}
            </:col>
          </.table>
          <p :if={@usages == []} class="hint">No activities have this item.</p>
        </section>

        <.change_history
          :if={@tab == :history}
          id="item-history"
          entries={@entries}
          timezone={@current_team.timezone}
          since="November 2026"
        />
      </main>
    </div>
    """
  end
end
