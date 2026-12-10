defmodule Web.EquipmentPlaceLive do
  use Web, :live_view_app_layout

  import Web.Components.Equipment

  alias App.Model.EquipmentKind
  alias App.Model.EquipmentPlace
  alias App.Operation.ChangeEquipmentCategory
  alias App.Operation.ChangeEquipmentPlace
  alias App.ViewData.EquipmentList
  alias App.ViewData.EquipmentSettings

  def mount(%{"id" => id}, _session, socket) do
    team = socket.assigns.current_team

    record =
      case socket.assigns.live_action do
        :place -> EquipmentPlace.find!(team, id)
        :category -> EquipmentKind.find!(team, id)
      end

    lists = EquipmentSettings.lists(team)
    ids = record |> items(lists) |> MapSet.new(& &1.id)

    socket =
      assign(socket,
        page_title: record.title,
        record: record,
        item_rows:
          lists.items |> EquipmentList.rows() |> Enum.filter(&MapSet.member?(ids, &1.item.id)),
        blocker: blocker(record, lists)
      )

    {:ok, socket}
  end

  defp items(%EquipmentPlace{} = place, lists),
    do: EquipmentSettings.place_items(place, lists.items)

  defp items(%EquipmentKind{} = kind, lists),
    do: EquipmentSettings.category_items(kind, lists.items)

  defp blocker(%EquipmentPlace{} = place, lists),
    do: if(ChangeEquipmentPlace.used?(place, lists), do: :in_use)

  defp blocker(%EquipmentKind{} = kind, lists),
    do: ChangeEquipmentCategory.delete_blocker(kind, lists)

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={~p"/teams/#{@current_team}/equipment"} />
      <:item label="Equipment settings" path={tab_path(@current_team, @live_action)} />
      <:item label={@record.title} />
    </.breadcrumbs>
    <h1 class="title">{@record.title}</h1>

    <div class="content-wrapper">
      <aside class="content-1/3">
        <dl :if={@live_action == :category} id="category-details">
          <dt>Type</dt>
          <dd>{Web.EquipmentSettingsLive.type_label(@record.item_type)}</dd>
        </dl>
        <dl :if={@blocker != :owned}>
          <dt>Actions</dt>
          <dd>
            <ul id="record-actions" class="action-list">
              <li>
                <.a id="record-rename" navigate={edit_path(@current_team, @live_action, @record)}>Rename {noun(
                  @live_action
                )}</.a>
              </li>
              <li :if={@blocker == nil}>
                <.a
                  id="record-delete"
                  href="#"
                  phx-click="delete"
                  phx-disable-with="Deleting…"
                  {confirm(@live_action, @record)}
                >Delete {noun(@live_action)}</.a>
              </li>
              <li :if={@blocker == :in_use} id="record-delete-blocked" class="text-text-muted">
                Delete {noun(@live_action)}: only with no items
              </li>
            </ul>
          </dd>
        </dl>
      </aside>
      <main class="content-2/3">
        <section id="record-items">
          <h2 class="heading">Items</h2>
          <.row_count count={length(@item_rows)} noun="items" id="items-count" />
          <.items_table :if={@item_rows != []} id="items" rows={@item_rows} team={@current_team} />
          <p :if={@item_rows == []} class="hint">
            No items {if @live_action == :place, do: "are in this place", else: "have this category"}.
          </p>
        </section>
      </main>
    </div>
    """
  end

  defp noun(:place), do: "place"
  defp noun(:category), do: "category"

  defp confirm(:place, record), do: Web.DeleteConfirm.place(record)
  defp confirm(:category, record), do: Web.DeleteConfirm.category(record)

  defp tab_path(team, :place), do: ~p"/teams/#{team}/equipment/settings/places"
  defp tab_path(team, :category), do: ~p"/teams/#{team}/equipment/settings/categories"

  defp edit_path(team, :place, record), do: ~p"/teams/#{team}/equipment/places/#{record.id}/edit"

  defp edit_path(team, :category, record),
    do: ~p"/teams/#{team}/equipment/categories/#{record.id}/edit"

  def handle_event("delete", _params, socket) do
    %{current_team: team, current_user: user, record: record, live_action: action} =
      socket.assigns

    now = DateTime.utc_now()

    result =
      case action do
        :place -> ChangeEquipmentPlace.delete(team, record, user, now)
        :category -> ChangeEquipmentCategory.delete(team, record, user, now)
      end

    case result do
      :ok ->
        {:noreply,
         socket
         |> put_flash(:info, "Deleted #{record.title}.")
         |> push_navigate(to: tab_path(team, action))}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}
    end
  end
end
