defmodule Web.ActivityEquipmentLive do
  use Web, :live_view_app_layout

  import Web.Components.Columns, only: [item_cell: 1]
  import Web.Components.Scanner

  alias App.Model.EquipmentItem
  alias App.Model.EquipmentUsage
  alias App.Operation.ChangeActivityEquipment

  # Adding equipment to an activity (#271). Items come from the last activity of the same
  # kind, from a search, or from a phone's camera scanning barcodes, into a list with hours
  # to check. Sending the list writes them to D4H as equipment usages. Templates are
  # applied on their own page, ActivityTemplateLive (#162).
  def mount(%{"id" => id} = params, _session, socket) do
    team = socket.assigns.current_team
    activity = Web.ActivityLive.fetch_activity(team, id)

    if activity.deleted_at do
      {:ok, Web.ActivityLive.leave_deleted(socket, activity)}
    else
      last = EquipmentUsage.last_activity_with_equipment(activity)

      socket =
        socket
        |> assign(page_title: "Add equipment", activity: activity, lines: [])
        |> assign(q: "", results: [], last: last)
        |> assign(scan_message: nil, scan_failed: false, changing: nil)
        |> assign(last_usages: if(last, do: EquipmentUsage.for_activity(last), else: []))
        |> load_usages()

      {:ok, assign(socket, changing: changing(socket.assigns.usages, params["change"]))}
    end
  end

  @doc """
  The hours an item from a search or a scan starts at: 2, South Fraser's most common. A fixed
  number, not the activity's length, as Andrew asked (2026-10-11). Templates set their own.
  """
  def default_minutes, do: 120

  defp load_usages(socket) do
    usages = EquipmentUsage.for_activity(socket.assigns.activity)
    used = MapSet.new(usages, & &1.equipment_item_id)
    assign(socket, usages: usages, used: used)
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Activities" path={~p"/teams/#{@current_team}/activities"} />
      <:item label={@activity.ref_id} path={~p"/teams/#{@current_team}/activities/#{@activity.id}"} />
      <:item label="Add equipment" />
    </.breadcrumbs>
    <h1 class="title">Add equipment</h1>
    <p class="lead">{@activity.title}</p>

    <div class="content-wrapper">
      <aside class="content-1/3">
        <section :if={@last} id="equipment-same-as-last" class="mb-8">
          <h2 class="heading">Same as last {@activity.activity_kind}</h2>
          <p class="hint">
            {@last.title}, {Service.Format.date_short(@last.started_at, @current_team.timezone)}
          </p>
          <ul class="mb-4">
            <li :for={item <- last_items(@last_usages)} id={"last-#{item.id}"}>
              <.item_cell item={item} link={false} />
              <span :if={item_state(item, @lines, @used) == :used} class="hint">
                On the activity already
              </span>
              <span :if={item_state(item, @lines, @used) == :listed} class="hint">
                In the list to add
              </span>
            </li>
          </ul>
          <.button
            id="equipment-add-last"
            type="button"
            phx-click="add-last"
            disabled={last_to_add(@last_usages, @lines, @used) == []}
          >
            Add {count_items(length(last_to_add(@last_usages, @lines, @used)))}
          </.button>
        </section>

        <section id="equipment-search" class="mb-8">
          <h2 class="heading">Find an item</h2>
          <div class="hidden pointer-coarse:block mb-4">
            <.qr_scanner
              id="equipment-scanner"
              label="Scan barcodes"
              reader={:barcode}
              data-continuous
            />
            <.scan_message message={@scan_message} scan_failed={@scan_failed} />
          </div>
          <.item_search q={@q} results={@results} />
        </section>

        <p class="hint">
          To add a template's items, tags, and groups in one step, <.a navigate={
            ~p"/teams/#{@current_team}/activities/#{@activity.id}/templates"
          }>apply a template</.a>.
        </p>
      </aside>

      <main class="content-2/3">
        <section id="equipment-to-add" class="mb-8">
          <h2 class="heading">To add</h2>
          <.form
            :if={@lines != []}
            for={%{}}
            id="equipment-lines"
            phx-change="hours"
            phx-submit="send"
          >
            <.lines_table :if={@lines != []} id="equipment-lines-table" lines={@lines} km />
            <.form_actions>
              <.button
                id="equipment-send"
                variant={:success}
                phx-disable-with="Adding…"
              >
                Add {count_items(length(@lines))}
              </.button>
              <.button
                id="equipment-cancel"
                navigate={~p"/teams/#{@current_team}/activities/#{@activity.id}"}
              >
                Cancel
              </.button>
            </.form_actions>
          </.form>
          <p :if={@lines == []} id="equipment-nothing-to-add" class="hint">
            Add items from the last {@activity.activity_kind}, a search, or a scan. Check the hours and a vehicle's km, then add them.
          </p>
        </section>

        <section id="equipment-on-activity">
          <h2 class="heading">On the activity</h2>
          <.row_count count={length(@usages)} noun="items" id="equipment-usages-count" />
          <.table
            :if={@usages != []}
            id="equipment-usages"
            rows={@usages}
            row_id={&"usage-#{&1.id}"}
            class="table-striped"
          >
            <:col :let={usage} label="Item">
              <.item_cell item={usage.equipment_item} team={@current_team} />
            </:col>
            <:col :let={usage} label="Used" align="right" class="w-px whitespace-nowrap">
              <.change_usage_form :if={@changing == usage.id} usage={usage} />
              <span :if={@changing != usage.id}>{amount(usage)}</span>
            </:col>
            <:col :let={usage} label="" align="right" class="w-px whitespace-nowrap">
              <span :if={@changing == usage.id} class="flex justify-end gap-2">
                <.button
                  id={"usage-save-#{usage.id}"}
                  form="usage-change-form"
                  size={:sm}
                  variant={:success}
                  phx-disable-with="Saving…"
                >
                  Save
                </.button>
                <.button
                  id={"usage-cancel-#{usage.id}"}
                  type="button"
                  size={:sm}
                  variant={:secondary}
                  phx-click="cancel-change"
                >
                  Cancel
                </.button>
              </span>
              <span :if={@changing != usage.id} class="flex justify-end gap-2">
                <.button
                  :if={changeable?(usage)}
                  id={"usage-change-#{usage.id}"}
                  type="button"
                  size={:sm}
                  variant={:secondary}
                  phx-click="change-usage"
                  phx-value-id={usage.id}
                >
                  Change
                </.button>
                <.button
                  id={"usage-remove-#{usage.id}"}
                  type="button"
                  size={:sm}
                  variant={:danger}
                  phx-click="remove-usage"
                  phx-disable-with="Removing…"
                  phx-value-id={usage.id}
                  data-confirm={"Remove #{usage.equipment_item.title} from this activity?"}
                >
                  Remove
                </.button>
              </span>
            </:col>
          </.table>
          <p :if={@usages == []} class="hint">No equipment on this activity yet.</p>
        </section>
      </main>
    </div>
    """
  end

  attr :usage, EquipmentUsage, required: true

  # One row's box for its hours or km (#876), saved by the row's Save button.
  defp change_usage_form(assigns) do
    ~H"""
    <.form
      for={%{}}
      id="usage-change-form"
      phx-submit="save-usage"
      class="flex items-center justify-end gap-2"
    >
      <input type="hidden" name="usage_id" value={@usage.id} />
      <input
        :if={EquipmentItem.takes_hours?(@usage.equipment_item)}
        type="text"
        id={"usage-hours-#{@usage.id}"}
        name="hours"
        value={Service.Convert.duration_text(@usage.minutes)}
        size="9"
        class="w-auto"
        autocomplete="off"
        phx-mounted={JS.focus()}
        aria-label={"Hours for #{@usage.equipment_item.title}, like 45m, 2h, or 2.5h"}
      />
      <input
        :if={EquipmentItem.takes_km?(@usage.equipment_item)}
        type="number"
        id={"usage-km-#{@usage.id}"}
        name="km"
        value={@usage.distance}
        min="0"
        step="1"
        class="w-16"
        phx-mounted={JS.focus()}
        aria-label={"Km for #{@usage.equipment_item.title}"}
      /> <span :if={EquipmentItem.takes_km?(@usage.equipment_item)} class="hint">km</span>
    </.form>
    """
  end

  @doc "Whether a usage's use can change here: hours for equipment, km for a vehicle."
  def changeable?(%EquipmentUsage{equipment_item: item}),
    do: EquipmentItem.takes_hours?(item) or EquipmentItem.takes_km?(item)

  @doc "What a usage counted: hours for equipment, km for a vehicle, a count for a supply."
  # A vehicle shows its km even when D4H holds minutes for it too, as Change edits the km.
  def amount(%EquipmentUsage{equipment_item: %EquipmentItem{item_type: "vehicle"}, distance: km})
      when is_integer(km) and km > 0,
      do: Service.Format.km(km)

  def amount(%EquipmentUsage{minutes: minutes}) when is_integer(minutes) and minutes > 0,
    do: Service.Format.duration(minutes)

  def amount(%EquipmentUsage{distance: km}) when is_integer(km) and km > 0,
    do: Service.Format.km(km)

  def amount(%EquipmentUsage{used: used}) when is_integer(used) and used > 0,
    do: "#{Service.Format.number(used)} used"

  def amount(%EquipmentUsage{}), do: ""

  attr :id, :string, required: true
  attr :lines, :list, required: true
  attr :km, :boolean, default: false, doc: "whether a vehicle takes km"

  @doc """
  The items about to be added, each with an hours field when D4H counts hours for it,
  and with `km` a km field for a vehicle. Shared with the template form, which has no km since
  each trip differs. Inputs are named `hours[item id]` and `km[item id]`.
  """
  def lines_table(assigns) do
    ~H"""
    <.row_count count={length(@lines)} noun="items" id={"#{@id}-count"} />
    <.table id={@id} rows={@lines} row_id={&"line-#{&1.item.id}"} class="table-striped">
      <:col :let={line} label="Item">
        <.item_cell item={line.item} link={false} />
        <span :if={line.item.kind} class="hint">{line.item.kind}</span>
      </:col>
      <:col :let={line} label={if @km, do: "Used", else: "Hours"} class="w-px whitespace-nowrap">
        <span class="flex items-center gap-2">
          <input
            :if={EquipmentItem.takes_hours?(line.item)}
            type="number"
            id={"hours-#{line.item.id}"}
            name={"hours[#{line.item.id}]"}
            value={line.hours}
            min="0"
            step="0.5"
            class="w-16"
            aria-label={"Hours for #{line.item.title}"}
          /> <span :if={@km and EquipmentItem.takes_hours?(line.item)} class="hint">hours</span>
          <input
            :if={@km and EquipmentItem.takes_km?(line.item)}
            type="number"
            id={"km-#{line.item.id}"}
            name={"km[#{line.item.id}]"}
            value={line.km}
            min="0"
            step="1"
            class="w-16"
            aria-label={"Km for #{line.item.title}"}
          /> <span :if={@km and EquipmentItem.takes_km?(line.item)} class="hint">km</span>
          <span
            :if={
              !EquipmentItem.takes_hours?(line.item) and
                !(@km and EquipmentItem.takes_km?(line.item))
            }
            class="hint"
          >
            {if EquipmentItem.takes_km?(line.item),
              do: "Not counted for vehicles",
              else: "Not counted"}
          </span>
        </span>
      </:col>
      <:col :let={line} label="" class="w-px whitespace-nowrap">
        <.button
          id={"line-remove-#{line.item.id}"}
          type="button"
          size={:sm}
          variant={:secondary}
          phx-click="remove-line"
          phx-value-id={line.item.id}
        >
          Remove
        </.button>
      </:col>
    </.table>
    """
  end

  attr :q, :string, required: true
  attr :results, :list, required: true

  @doc "A search box for items, with an add button for each one found. Shared with the template form."
  def item_search(assigns) do
    ~H"""
    <.form for={%{}} id="item-search-form" phx-change="search" phx-submit="search">
      <.input
        id="item-search"
        name="q"
        value={@q}
        label="Search"
        placeholder="Name, barcode, or serial"
        phx-debounce="200"
        autocomplete="off"
      />
    </.form>
    <.table
      :if={@results != []}
      id="item-search-results"
      rows={@results}
      row_id={&"result-#{&1.id}"}
      class="table-striped"
    >
      <:col :let={item} label="Item">
        <.item_cell item={item} link={false} />
        <span :if={item.kind} class="hint">{item.kind}</span>
      </:col>
      <:col :let={item} label="" class="w-px whitespace-nowrap">
        <.button
          id={"item-add-#{item.id}"}
          type="button"
          size={:sm}
          phx-click="add-item"
          phx-value-id={item.id}
        >
          Add
        </.button>
      </:col>
    </.table>
    <p :if={@q != "" and @results == []} class="hint">No items match "{@q}".</p>
    """
  end

  attr :message, :any, required: true, doc: "{band kind, text}, or nil"
  attr :scan_failed, :boolean, required: true

  @doc "What the last scan did, under the scanner. Shared with the equipment page."
  def scan_message(assigns) do
    ~H"""
    <.band
      :if={@message}
      id="scan-message"
      role="status"
      kind={elem(@message, 0)}
      title={elem(@message, 1)}
      class="mt-4"
    />
    <p :if={@scan_failed} id="scan-failed" class="text-danger-text mt-2">
      The camera did not start. Allow camera access, or type the barcode in the search.
    </p>
    """
  end

  @doc "The answer to a scan that matches no item."
  def no_item_text(code), do: "No item has the barcode #{String.trim(code)}."

  @doc """
  Whether `item` can go in the list to add: `:add`, `:out` when lost or retired, `:used`
  when on the activity (`used` holds their ids), or `:listed` when in `lines` already.
  """
  def item_state(%EquipmentItem{} = item, lines, used) do
    cond do
      not EquipmentItem.usable?(item) -> :out
      MapSet.member?(used, item.id) -> :used
      Enum.any?(lines, &(&1.item.id == item.id)) -> :listed
      true -> :add
    end
  end

  @doc """
  What a scan of `item`, nil when no item has the barcode, does to the list: `:add`,
  `:already` when the item is listed or on the activity, or `:refused`. Each comes with
  the text to show. `used` holds the ids of the items on the activity.
  """
  def scan_result(nil, code, _lines, _used), do: {:refused, no_item_text(code)}

  def scan_result(%EquipmentItem{} = item, _code, lines, used) do
    case item_state(item, lines, used) do
      :out -> {:refused, "#{item.title} cannot be added. It is #{item.status}."}
      :used -> {:already, "#{item.title} is already on this activity."}
      :listed -> {:already, "#{item.title} is already in the list to add."}
      :add -> {:add, "Added #{item.title}."}
    end
  end

  # The last activity's items, once each.
  defp last_items(usages), do: usages |> Enum.map(& &1.equipment_item) |> Enum.uniq_by(& &1.id)

  # The last activity's usages Same as last adds: the button counts them.
  defp last_to_add(usages, lines, used) do
    usages
    |> Enum.uniq_by(& &1.equipment_item_id)
    |> Enum.filter(&(item_state(&1.equipment_item, lines, used) == :add))
  end

  @doc """
  `lines` with `new` added at the end, each `{item, minutes}`. Items already in `lines`,
  or in `skip` (ids of items to leave out), aren't added twice.
  """
  def add_lines(lines, new, skip \\ MapSet.new()) do
    have = MapSet.new(lines, & &1.item.id)

    added =
      new
      |> Enum.uniq_by(fn {item, _minutes} -> item.id end)
      |> Enum.reject(fn {item, _minutes} ->
        MapSet.member?(have, item.id) or MapSet.member?(skip, item.id)
      end)
      |> Enum.map(fn {item, minutes} ->
        %{item: item, hours: Service.Convert.minutes_to_hours(minutes), km: ""}
      end)

    lines ++ added
  end

  @doc """
  `lines` with what was typed in `params`: `hours` and `km`, each a map of item id (as
  text) to the number typed.
  """
  def put_typed(lines, params) do
    hours = params["hours"] || %{}
    km = params["km"] || %{}

    Enum.map(lines, fn line ->
      id = Integer.to_string(line.item.id)
      %{line | hours: Map.get(hours, id, line.hours), km: Map.get(km, id, line.km)}
    end)
  end

  @doc "A line as ChangeActivityEquipment.add/6 takes it. Shared with ActivityTemplateLive."
  def to_add(line),
    do: %{
      item: line.item,
      minutes: Service.Convert.hours_to_minutes(line.hours),
      km: parse_km(line.km)
    }

  @doc "Whole km from the text typed, or nil when it is blank or not a number."
  def parse_km(text) do
    case text |> to_string() |> String.trim() |> Integer.parse() do
      {km, ""} when km >= 0 -> km
      _other -> nil
    end
  end

  def remove_line(lines, id), do: Enum.reject(lines, &(Integer.to_string(&1.item.id) == id))

  @doc "Items found for `q`, without the ones whose ids are in `skip`."
  def search(team, q, skip),
    do: team.id |> EquipmentItem.search(q) |> Enum.reject(&MapSet.member?(skip, &1.id))

  def handle_event("add-last", _params, socket) do
    %{last_usages: usages, lines: lines, used: used} = socket.assigns

    new =
      for usage <- last_to_add(usages, lines, used),
          do: {usage.equipment_item, usage.minutes || default_minutes()}

    {:noreply, add(socket, new)}
  end

  def handle_event("add-item", %{"id" => id}, socket) do
    item = EquipmentItem.find!(socket.assigns.current_team, id)
    {:noreply, add(socket, [{item, default_minutes()}])}
  end

  def handle_event("scanned", %{"code" => code}, socket) do
    item = EquipmentItem.find_by_code(socket.assigns.current_team.id, code)

    socket =
      case scan_result(item, code, socket.assigns.lines, socket.assigns.used) do
        {:add, text} ->
          socket |> add([{item, default_minutes()}]) |> scanned(:success, text)

        {:already, text} ->
          scanned(socket, :warning, text)

        {:refused, text} ->
          scanned(socket, :danger, text)
      end

    {:noreply, socket}
  end

  def handle_event("scan_failed", _params, socket),
    do: {:noreply, assign(socket, scan_failed: true)}

  def handle_event("remove-line", %{"id" => id}, socket),
    do: {:noreply, assign(socket, lines: remove_line(socket.assigns.lines, id))}

  def handle_event("search", %{"q" => q}, socket) do
    skip = MapSet.union(socket.assigns.used, MapSet.new(socket.assigns.lines, & &1.item.id))
    results = search(socket.assigns.current_team, q, skip)
    {:noreply, assign(socket, q: q, results: results)}
  end

  def handle_event("hours", params, socket),
    do: {:noreply, assign(socket, lines: put_typed(socket.assigns.lines, params))}

  def handle_event("send", params, socket) do
    %{current_team: team, current_user: user, activity: activity} = socket.assigns
    lines = socket.assigns.lines |> put_typed(params) |> Enum.map(&to_add/1)

    case ChangeActivityEquipment.add(team, activity, lines, [], user, DateTime.utc_now()) do
      {:ok, rows} ->
        socket =
          socket
          |> put_flash(
            ChangeActivityEquipment.flash_kind(rows),
            ChangeActivityEquipment.result_text(rows, "added")
          )
          |> push_navigate(to: ~p"/teams/#{team}/activities/#{activity.id}/equipment")

        {:noreply, socket}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("change-usage", %{"id" => id}, socket),
    do: {:noreply, assign(socket, changing: String.to_integer(id))}

  def handle_event("cancel-change", _params, socket),
    do: {:noreply, assign(socket, changing: nil)}

  def handle_event("save-usage", %{"usage_id" => id} = params, socket) do
    %{current_team: team, current_user: user, activity: activity} = socket.assigns
    usage = Enum.find(socket.assigns.usages, &(Integer.to_string(&1.id) == id))

    case typed_use(usage, params) do
      {:ok, minutes, km} ->
        result =
          ChangeActivityEquipment.change(
            team,
            activity,
            usage,
            minutes,
            km,
            user,
            DateTime.utc_now()
          )

        {:noreply, changed(socket, result)}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("remove-usage", %{"id" => id}, socket) do
    %{current_team: team, current_user: user, activity: activity} = socket.assigns

    case Enum.find(socket.assigns.usages, &(Integer.to_string(&1.id) == id)) do
      nil ->
        {:noreply, socket}

      usage ->
        case ChangeActivityEquipment.remove(team, activity, usage, user, DateTime.utc_now()) do
          {:ok, rows} ->
            {:noreply,
             socket
             |> put_flash(
               ChangeActivityEquipment.flash_kind(rows),
               ChangeActivityEquipment.result_text(rows, "removed")
             )
             |> load_usages()}

          {:error, text} ->
            {:noreply, put_flash(socket, :error, text)}
        end
    end
  end

  # The usage the Equipment tab's Change opened, when it's still on the activity (#876).
  defp changing(usages, id) do
    usage = Enum.find(usages, &(Integer.to_string(&1.id) == id))
    if usage && changeable?(usage), do: usage.id
  end

  # The minutes or km typed into a row's box.
  defp typed_use(nil, _params), do: {:error, "This item is off the activity already."}

  defp typed_use(_usage, %{"hours" => text}) do
    case Service.Convert.parse_duration(text) do
      nil -> {:error, "Type the hours like 45m, 2h, or 2.5h."}
      minutes -> {:ok, minutes, nil}
    end
  end

  defp typed_use(_usage, %{"km" => text}) do
    case parse_km(text) do
      nil -> {:error, "Type the km as a whole number."}
      km -> {:ok, nil, km}
    end
  end

  defp changed(socket, {:ok, []}), do: assign(socket, changing: nil)

  defp changed(socket, {:ok, rows}) do
    socket
    |> put_flash(
      ChangeActivityEquipment.flash_kind(rows),
      ChangeActivityEquipment.result_text(rows, "changed")
    )
    |> assign(changing: nil)
    |> load_usages()
  end

  defp changed(socket, {:error, text}), do: put_flash(socket, :error, text)

  defp add(socket, new) do
    lines = add_lines(socket.assigns.lines, new, socket.assigns.used)

    results =
      Enum.reject(socket.assigns.results, fn item ->
        Enum.any?(lines, &(&1.item.id == item.id))
      end)

    assign(socket, lines: lines, results: results)
  end

  defp scanned(socket, kind, text) do
    socket
    |> assign(scan_message: {kind, text})
    |> push_event("scan-sound", %{sound: if(kind == :success, do: :ok, else: :error)})
  end

  defp count_items(n), do: Service.Format.count(n, one: "%d item", many: "%d items")
end
