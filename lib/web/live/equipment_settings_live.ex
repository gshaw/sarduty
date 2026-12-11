defmodule Web.EquipmentSettingsLive do
  use Web, :live_view_app_layout

  alias App.Adapter.D4H
  alias App.ViewData.EquipmentSettings

  def mount(_params, _session, socket) do
    team = socket.assigns.current_team
    lists = EquipmentSettings.lists(team)

    socket =
      assign(socket,
        records?: D4H.records?(team),
        brand_rows: EquipmentSettings.brand_rows(lists),
        place_rows: EquipmentSettings.place_rows(lists),
        category_rows: EquipmentSettings.category_rows(lists)
      )

    {:ok, socket}
  end

  def handle_params(_params, _uri, socket),
    do: {:noreply, assign(socket, page_title: page_title(socket.assigns.live_action))}

  defp page_title(:brands), do: "Equipment settings"
  defp page_title(:places), do: "Equipment settings · Item places"
  defp page_title(:categories), do: "Equipment settings · Categories"

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={~p"/teams/#{@current_team}/equipment"} />
      <:item label="Equipment settings" />
    </.breadcrumbs>
    <h1 class="title">Equipment settings</h1>
    <.tabs label="Equipment settings">
      <:tab
        navigate={~p"/teams/#{@current_team}/equipment/settings"}
        current={@live_action == :brands}
      >
        Brands and models
      </:tab>
      <:tab
        navigate={~p"/teams/#{@current_team}/equipment/settings/places"}
        current={@live_action == :places}
      >
        Item places
      </:tab>
      <:tab
        navigate={~p"/teams/#{@current_team}/equipment/settings/categories"}
        current={@live_action == :categories}
      >
        Categories
      </:tab>
    </.tabs>
    <section :if={@live_action == :brands} id="brands-tab">
      <p class="lead measure">
        The names on your team's items. Rename one to fix every item that has it.
      </p>
      <p :if={!@records?} id="brands-elsewhere" class="measure">
        Set an item's brand and model in {@service}.
      </p>
      <.page_actions id="brands-actions">
        <:action
          :if={!@records?}
          id="brands-open-service"
          kind={:external}
          href={D4H.build_url(@current_team)}
        >
          Open {@service}
        </:action>
      </.page_actions>
      <.row_count count={length(@brand_rows)} noun="brands" id="brands-count" />
      <.table
        :if={@brand_rows != []}
        id="brands"
        rows={@brand_rows}
        row_id={&"brand-#{&1.brand.id}"}
        class="table-striped"
      >
        <:col :let={row} label="Brand">
          <.a navigate={~p"/teams/#{@current_team}/equipment/brands/#{row.brand.id}"}>{row.brand.title}</.a>
        </:col>
        <:col :let={row} label="Models">
          <.models models={row.models} />
        </:col>
        <:col :let={row} label="Items" align="right" class="w-px whitespace-nowrap">
          <.unused_or_count count={row.count} />
        </:col>
      </.table>
      <.empty_state :if={@brand_rows == []} id="no-brands" title="No brands yet">
        {if @records?,
          do: "Set a brand with Add item or Change item.",
          else: "Brands come from your team's items in #{@service}."}
      </.empty_state>
    </section>
    <section :if={@live_action == :places} id="places-tab">
      <p class="lead measure">
        Where your team keeps items. Rename one to change it for every item in it.
      </p>
      <.row_count count={length(@place_rows)} noun="places" id="places-count" />
      <.table
        :if={@place_rows != []}
        id="places"
        rows={@place_rows}
        row_id={&"place-#{&1.place.id}"}
        class="table-striped"
      >
        <:col :let={row} label="Place">
          <.a navigate={~p"/teams/#{@current_team}/equipment/places/#{row.place.id}"}>{row.place.title}</.a>
        </:col>
        <:col :let={row} label="Items" align="right" class="w-px whitespace-nowrap">
          <.badge :if={!row.used?}>Unused</.badge>
          <span :if={row.used?}>{Service.Format.number(row.count)}</span>
        </:col>
      </.table>
      <.empty_state :if={@place_rows == []} id="no-places" title="No item places yet">
        Add a place to an item from {if @records?, do: "Add item or Change item", else: "Add item"}.
      </.empty_state>
    </section>
    <section :if={@live_action == :categories} id="categories-tab">
      <p class="lead measure">
        How your team groups its items, such as Radio. Every item needs one.
      </p>
      <p :if={!@records?} id="categories-elsewhere" class="measure">
        Add a category in {@service}.
      </p>
      <.page_actions id="categories-actions" primary={@records?}>
        <:action
          :if={@records?}
          id="category-add"
          navigate={~p"/teams/#{@current_team}/equipment/categories/new"}
        >
          Add category
        </:action>
        <:action
          :if={!@records?}
          id="categories-open-service"
          kind={:external}
          href={D4H.build_url(@current_team)}
        >
          Open {@service}
        </:action>
      </.page_actions>
      <.row_count count={length(@category_rows)} noun="categories" id="categories-count" />
      <.table
        :if={@category_rows != []}
        id="categories"
        rows={@category_rows}
        row_id={&"category-#{&1.kind.id}"}
        class="table-striped"
      >
        <:col :let={row} label="Category">
          <.a navigate={~p"/teams/#{@current_team}/equipment/categories/#{row.kind.id}"}>{row.kind.title}</.a>
        </:col>
        <:col :let={row} label="Type">{type_label(row.kind.item_type)}</:col>
        <:col :let={row} label="Items" align="right" class="w-px whitespace-nowrap">
          <.unused_or_count count={row.count} />
        </:col>
      </.table>
      <.empty_state :if={@category_rows == []} id="no-categories" title="No categories yet">
        {if @records?,
          do: "Add one for each kind of item your team keeps, such as Radio.",
          else: "Add categories in #{@service}."}
      </.empty_state>
    </section>
    """
  end

  attr :models, :list, required: true

  defp models(assigns) do
    ~H"""
    <span :for={{entry, index} <- Enum.with_index(@models)}>{if index > 0, do: ", "}{entry.model.title}
    <span :if={entry.count > 0}>({Service.Format.number(entry.count)})</span><span
      :if={entry.count == 0}
      class="text-text-muted"
    >(unused)</span></span>
    """
  end

  attr :count, :integer, required: true

  defp unused_or_count(assigns) do
    ~H"""
    <.badge :if={@count == 0}>Unused</.badge>
    <span :if={@count > 0}>{Service.Format.number(@count)}</span>
    """
  end

  def type_label(nil), do: nil
  def type_label(type), do: String.capitalize(type)
end
