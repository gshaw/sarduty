defmodule Web.EquipmentCollectionLive do
  use Web,
      {:live_view_app_layout, access: :team, view_events: ["change", "scanned", "scan_failed"]}

  import Web.ActivityEquipmentLive, only: [scan_message: 1, no_item_text: 1]
  import Web.Components.Equipment
  import Web.Components.FilterBar
  import Web.Components.Scanner
  import Web.Components.StatSwitch

  alias App.Adapter.D4H
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentItem
  alias App.Model.Member
  alias App.Model.Standing
  alias App.Model.Team
  alias App.Operation.RunEquipmentBatch
  alias App.ViewData.EquipmentList
  alias Web.BatchPages

  # The team's equipment, copied from D4H or SAR Duty Records (#271), in one table on every
  # tile, grouped by where it is. A long list opens collapsed, so the page starts as its
  # places with counts; a search or a filter opens it. A Records team adds items here. On a
  # phone, scanning a barcode opens its item. Members browse it too (#1250), without Add
  # item and Equipment settings. Where takes a member too,
  # `?place=member-<id>` (#490), or retiring members, `?place=retiring` (#514), and opens
  # on All, as the member's sidebar and Equipment tab count.
  def mount(_params, _session, socket) do
    rows = socket.assigns.current_team.id |> EquipmentItem.get_all() |> EquipmentList.rows()

    socket =
      assign(socket,
        page_title: "Equipment",
        rows: rows,
        place_options:
          EquipmentList.place_options(rows, Team.retiring?(socket.assigns.current_team)),
        category_options: [{"All", ""} | EquipmentList.categories(rows)],
        batches?: EquipmentBatch.on?(socket.assigns.current_team),
        batches: batches(socket.assigns.current_team),
        scan_message: nil,
        scan_failed: false
      )

    {:ok, socket}
  end

  # One a send left :sending when it died is settled here too, so it never reads Sending
  # with nothing running.
  defp batches(team) do
    if EquipmentBatch.on?(team),
      do: team |> EquipmentBatch.get_all() |> Enum.map(&settled/1),
      else: []
  end

  defp settled(%{status: :sending} = batch), do: RunEquipmentBatch.settle(batch)
  defp settled(batch), do: batch

  def handle_params(params, _uri, socket) do
    fields = read_fields(params)
    {show, default_show} = read_show(params, fields.place)

    socket
    |> assign(
      show: show,
      default_show: default_show,
      # Each tile but All names its rows' status already.
      item_status?: show == "all",
      q: fields.q,
      held_place?: EquipmentList.held_place?(fields.place),
      by_holder?: EquipmentList.by_holder?(fields.place),
      form: filter_form(fields, show, default_show)
    )
    |> assign_rows(fields, show)
    |> then(&{:noreply, &1})
  end

  defp assign_rows(socket, %{place: place} = fields, show) do
    now = DateTime.utc_now()
    held = held_in(socket.assigns.current_team, place, now)

    narrowed =
      socket.assigns.rows
      |> EquipmentList.narrow(place, fields.category, held)
      |> EquipmentList.expiring(fields.expires, now)

    rows = EquipmentList.filter(narrowed, show, fields.q, now)

    assign(socket,
      show_counts: show_counts(narrowed, fields.q, now),
      count: length(rows),
      collapsed?: EquipmentList.collapsed?(rows, fields),
      groups: groups(rows, place, held)
    )
  end

  defp read_fields(params) do
    %{
      q: String.trim(params["q"] || ""),
      place: params["place"] || "",
      category: params["category"] || "",
      expires: if(params["expires"] == "soon", do: "soon", else: "")
    }
  end

  # A held place opens on All: retired items are still with the member (#490).
  defp read_show(params, place) do
    default_show = if EquipmentList.held_place?(place), do: "all", else: "in-service"

    show =
      if params["show"] in EquipmentList.show_values(), do: params["show"], else: default_show

    {show, default_show}
  end

  # The default show stays out of the URL, so a new place opens on its own default.
  defp filter_form(fields, show, default_show) do
    fields
    |> Map.put(:show, if(show == default_show, do: "", else: show))
    |> Map.new(fn {key, value} -> {Atom.to_string(key), value} end)
    |> to_form(as: "form")
  end

  def handle_event("change", %{"form" => form}, socket) do
    params =
      form
      |> Map.take(["q", "place", "category", "expires", "show"])
      |> Map.reject(&(elem(&1, 1) == ""))

    {:noreply,
     push_patch(socket, to: filter_path(socket.assigns.current_team, params), replace: true)}
  end

  # A scan opens the item, even a retired one: this page finds items, it does not add them.
  def handle_event("scanned", %{"code" => code}, socket) do
    team = socket.assigns.current_team

    case EquipmentItem.find_by_code(team.id, code) do
      nil ->
        {:noreply,
         socket
         |> assign(scan_message: {:danger, no_item_text(code)})
         |> push_event("scan-sound", %{sound: :error})}

      item ->
        {:noreply, push_navigate(socket, to: ~p"/teams/#{team}/equipment/#{item.id}")}
    end
  end

  def handle_event("scan_failed", _params, socket),
    do: {:noreply, assign(socket, scan_failed: true)}

  # Each stat switch tile's count, in the place and category picked, and the search
  # (#935): a search shows on the tiles where its matches are.
  defp show_counts(narrowed, q, now) do
    Map.new(EquipmentList.show_values(), fn value ->
      {value, length(EquipmentList.filter(narrowed, value, q, now))}
    end)
  end

  # What a held place lists, keyed by item id: what retiring members hold, or what a
  # member holds, looked up through the team, to their name. None for any other place,
  # or another team's member.
  defp held_in(team, "retiring", now),
    do: EquipmentItem.holders(team, Standing.retiring_member_ids_query(team, now))

  defp held_in(team, place, _now) do
    holder = EquipmentList.member_id(place) && Member.find(team, EquipmentList.member_id(place))

    if holder,
      do: team |> EquipmentItem.held_by(holder) |> Map.new(&{&1.id, holder.name}),
      else: %{}
  end

  # Several members' items group by member, in one table; one member's under their name;
  # anything else by place.
  defp groups(rows, place, held) do
    cond do
      EquipmentList.by_holder?(place) -> EquipmentList.group_by_holder(rows)
      EquipmentList.held_place?(place) -> EquipmentList.group_held(rows, held)
      true -> EquipmentList.group(rows)
    end
  end

  defp filter_path(team, params), do: ~p"/teams/#{team}/equipment?#{params}"

  # The page's path with some filters changed, for the filter bar's chips.
  defp path_fn(team, form) do
    fn changes ->
      params =
        form.params
        |> Map.merge(Map.new(changes, fn {key, value} -> {Atom.to_string(key), value} end))
        |> Map.reject(&(elem(&1, 1) == ""))

      filter_path(team, params)
    end
  end

  def render(assigns) do
    ~H"""
    <h1 class="title">{@page_title}</h1>
    <.page_actions :if={@team_admin?} id="equipment-actions" primary>
      <:action id="equipment-add" navigate={~p"/teams/#{@current_team}/equipment/new"}>
        Add item
      </:action>
      <:action
        :if={@batches?}
        id="equipment-add-batch"
        navigate={~p"/teams/#{@current_team}/equipment/batches/new"}
      >
        Add batch
      </:action>
      <:action id="equipment-labels" navigate={~p"/teams/#{@current_team}/equipment/labels"}>
        Print labels
      </:action>
      <:action id="equipment-settings" navigate={~p"/teams/#{@current_team}/equipment/settings"}>
        Equipment settings
      </:action>
    </.page_actions>

    <.stat_switch :if={@rows != []} id="equipment-switch" label="Show">
      <:view
        :for={{label, value} <- EquipmentList.shows()}
        id={"equipment-view-#{value}"}
        patch={path_fn(@current_team, @form).(show: if(value == @default_show, do: "", else: value))}
        current={@show == value}
        count={@show_counts[value]}
      >
        {label}
      </:view>
    </.stat_switch>

    <div :if={@rows != []} class="hidden pointer-coarse:block measure mb-6">
      <.qr_scanner
        id="equipment-scanner"
        label="Scan a barcode"
        reader={:barcode}
        variant={:secondary}
      />
      <.scan_message message={@scan_message} scan_failed={@scan_failed} />
    </div>

    <.filter_bar
      for={@form}
      id="equipment-filter"
      count={Service.Format.count(@count, one: "%d item", many: "%d items")}
      repeats={@count == @show_counts[@show]}
      clear={filter_path(@current_team, %{})}
      path_fn={path_fn(@current_team, @form)}
      hidden={[@form[:show]]}
    >
      <:search field={@form[:q]} placeholder="Name, model, barcode, or serial" />
      <:filter
        field={@form[:place]}
        label="Where"
        type="combobox"
        options={@place_options}
        default=""
      />
      <:filter field={@form[:category]} label="Category" options={@category_options} default="" />
      <:filter
        field={@form[:expires]}
        label="Expires"
        options={EquipmentList.expires_options()}
        default=""
      />
      <:summary_end :if={(@by_holder? or !@held_place?) and length(@groups) > 1}>
        <.collapse_all
          table={if @by_holder?, do: "equipment-holders", else: "equipment-items"}
          collapsed={@collapsed?}
        />
      </:summary_end>
    </.filter_bar>

    <%!-- Several members' items: one table, so the columns line up, a title row each. --%>
    <.table
      :if={@by_holder? and @groups != []}
      id="equipment-holders"
      groups={
        for {id, name, rows} <- @groups,
            do: %{id: "member-#{id}", title: "#{name} · #{length(rows)}", rows: rows}
      }
      row_id={&"item-#{&1.item.id}"}
      class="table-striped"
    >
      <:col :let={row} label="Item">
        <.item_cell item={row.item} team={@current_team} status={@item_status?} />
      </:col>
      <:col :let={row} label="Model">{EquipmentItem.model_label(row.item)}</:col>
      <:col :let={row} label="Where">
        <.where_cell row={row} team={@current_team} under={:holder} />
      </:col>
      <:col :let={row} label="Category">{row.item.kind}</:col>
      <:col :let={row} label="Barcode" class="w-px whitespace-nowrap">{row.item.barcode}</:col>
      <:col :let={row} label="Expires" class="w-px whitespace-nowrap">
        <.expires_cell value={row.item.expires_at} timezone={@current_team.timezone} />
      </:col>
    </.table>

    <%!-- A member's items, as their Equipment tab shows them. --%>
    <section
      :for={{place, rows} <- if(@held_place? and !@by_holder?, do: @groups, else: [])}
      id={"place-#{slug(place)}"}
      class="mb-8"
    >
      <h2 class="heading">{place}</h2>
      <.held_table
        id={"equipment-#{slug(place)}"}
        rows={rows}
        team={@current_team}
        status={@item_status?}
        count={false}
      />
    </section>

    <%!-- Places: one table, so the columns line up, a title row each. --%>
    <.table
      :if={!@by_holder? and !@held_place? and @groups != []}
      id="equipment-items"
      collapsed={@collapsed?}
      groups={
        for {place, rows} <- @groups,
            do: %{id: "place-#{slug(place)}", title: "#{place} · #{length(rows)}", rows: rows}
      }
      row_id={&"item-#{&1.item.id}"}
      class="table-striped"
    >
      <:col :let={row} label="Item">
        <.item_cell item={row.item} team={@current_team} status={@item_status?} />
      </:col>
      <:col :let={row} label="Model">{EquipmentItem.model_label(row.item)}</:col>
      <:col :let={row} label="Where">
        <.where_cell row={row} team={@current_team} under={:place} />
      </:col>
      <:col :let={row} label="Category">{row.item.kind}</:col>
      <:col :let={row} label="Barcode" class="w-px whitespace-nowrap">{row.item.barcode}</:col>
      <:col :let={row} label="Expires" class="w-px whitespace-nowrap">
        <.expires_cell value={row.item.expires_at} timezone={@current_team.timezone} />
      </:col>
    </.table>

    <.empty_state :if={@rows == []} id="no-equipment" title="No equipment yet">
      {no_equipment_text(@current_team, @team_admin?)}
    </.empty_state>
    <.empty_state
      :if={@rows != [] and @groups == []}
      id="no-matching-equipment"
      title="No items match"
    >
      Change the search or the filters.
    </.empty_state>

    <section :if={@batches != []} id="equipment-batches" class="mt-12">
      <h2 class="heading">Batches</h2>
      <.row_count count={length(@batches)} noun="batches" id="equipment-batches-count" />
      <.table id="equipment-batches-table" rows={@batches} row_id={&"batch-#{&1.id}"}>
        <:col :let={batch} label="Name">
          <.a navigate={BatchPages.list_path(@current_team, batch)}>{batch.name}</.a>
        </:col>
        <:col :let={batch} label="Status" class="w-px whitespace-nowrap">
          {EquipmentBatch.status_label(batch.status)}
        </:col>
      </.table>
    </section>
    """
  end

  defp no_equipment_text(team, team_admin?) do
    cond do
      !D4H.records?(team) -> "Equipment comes in with each refresh."
      team_admin? -> "Add the team's first item."
      true -> "Items show here once a team admin adds them."
    end
  end

  defp slug(place), do: place |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-")
end
