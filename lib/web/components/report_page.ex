defmodule Web.Components.ReportPage do
  @moduledoc """
  A report run as a page (#784): the tiles, search box, filters, sortable headers, and
  pages its clauses draw (App.Report.View), around its rows. A report without them is
  its rows alone, with their count.

  On the report's page, each control is a link or a form whose change patches the URL.
  In the editor, `click` turns them into events, so a pick changes the preview, not the
  page. A list such as Activities draws its own cells in the `table` slot, and ends, for
  a team admin, with Save as report and Download CSV (#784).
  """
  use Web, :function_component

  import Web.Components.A
  import Web.Components.FilterBar
  import Web.Components.PageActions
  import Web.Components.Pagination
  import Web.Components.ReportChart
  import Web.Components.ReportPhotos
  import Web.Components.ReportTable
  import Web.Components.StatSwitch

  alias App.Report.View
  alias Phoenix.LiveView.JS
  alias Plug.Conn.Query
  alias Service.Format

  attr :id, :string, required: true
  attr :view, View, required: true
  attr :records, :map, required: true, doc: "from App.ViewData.ReportRecords.load/3"
  attr :team, :any, required: true
  attr :now, :any, required: true
  attr :maps_app, :string, default: "google", doc: "the viewer's maps_app, for a place"

  attr :path_fn, :any,
    default: nil,
    doc: "the page's path with picks changed, or `:clear` for none; nil in the editor"

  attr :form, :any, default: nil, doc: "the controls' form, from `controls_form/1`"
  attr :count, :string, default: nil, doc: "the line over the rows, when not the count"
  attr :marker, :any, default: nil, doc: "a tile's value to its marker, or nil for none"
  attr :icon, :any, default: nil, doc: "a tile's value to its icon's name, or nil for none"

  attr :combobox, :list,
    default: [],
    doc: "the filters drawn as a combobox, by name: those that list the team's own names"

  attr :save_path, :string,
    default: nil,
    doc: "Save as report for a list, with its picks; nil for none, such as for a member"

  attr :csv_path, :string, default: nil, doc: "the list's rows as CSV, every page"

  slot :table, doc: "the page's own table for the rows, in place of the report's cells"

  def report_page(assigns) do
    view = assigns.view
    switch_menu = switch_menu(view)
    filters = Enum.map(List.wrap(switch_menu) ++ view.filters, &menu(&1, assigns.combobox))

    assigns =
      assign(assigns,
        bar?: view.search? or filters != [],
        filters: filters,
        switch_menu?: switch_menu != nil
      )

    ~H"""
    <.stat_switch :if={@view.switch} id={"#{@id}-switch"} label={@view.switch.label}>
      <:view
        :for={tile <- @view.switch.tiles}
        id={"#{@id}-tile-#{tile.value}"}
        patch={@path_fn && @path_fn.([{@view.switch.name, tile.value}, page: nil])}
        click={!@path_fn && pick(@view.switch.name, tile.value)}
        current={@view.switch.picked == tile.value}
        count={tile.count}
        marker={@marker && @marker.(tile.value)}
        icon={@icon && @icon.(tile.value)}
      >
        {tile.label}
      </:view>
    </.stat_switch>

    <.filter_bar
      :if={@bar? and @path_fn}
      for={@form}
      id={"#{@id}-filters"}
      count={@count || count(@view)}
      dates={dates(@view)}
      repeats={repeats?(@view)}
      clear={@path_fn.(:clear)}
      path_fn={@path_fn}
      page={@view.page}
      hidden={hidden(@form, @view, @switch_menu?)}
    >
      <:search :if={@view.search?} field={@form["q"]} />
      <:filter
        :for={filter <- @filters}
        field={field(@form, filter)}
        label={filter.label}
        options={filter.options}
        default={filter.default || ""}
        more={filter.more}
        type={filter.type}
        all={!filter[:period]}
        dates={date_boxes("values[#{filter.name}]", "#{@id}-filters-#{filter.name}", filter[:dates])}
      />
    </.filter_bar>

    <div :if={@bar? and !@path_fn} id={"#{@id}-filters"} class="flex flex-wrap gap-4">
      <.input
        :if={@view.search?}
        type="search"
        id={"#{@id}-q"}
        name="report[values][q]"
        value={@view.q}
        label="Search"
        phx-debounce="300"
      />
      <%= for filter <- Enum.map(@view.filters, &editor_menu/1) do %>
        <.input
          type={filter.type}
          id={"#{@id}-filter-#{filter.name}"}
          name={"report[values][#{filter.name}]"}
          value={filter.picked}
          label={filter.label}
          options={filter.options}
        />
        <.input
          :for={
            box <-
              date_boxes(
                "report[values][#{filter.name}]",
                "#{@id}-filter-#{filter.name}",
                filter[:dates]
              )
          }
          type="date"
          id={box.id}
          name={box.name}
          value={box.value}
          label={box.label}
          min={box.min}
          max={box.max}
        />
      <% end %>
    </div>

    <.report_chart
      :if={@view.chart && !photos?(@view)}
      id={"#{@id}-chart"}
      chart={@view.chart}
      records={@records}
      team={@team}
      now={@now}
    />

    <p :if={!@bar? or !@path_fn} id={"#{@id}-count"} class="hint">
      {@count || with_dates(count(@view), @view)}
    </p>

    {render_slot(@table)}

    <.report_photos
      :if={@table == [] and @view.result.rows != [] and photos?(@view)}
      id={"#{@id}-photos"}
      result={@view.result}
      records={@records}
      team={@team}
    />

    <.report_table
      :if={@table == [] and @view.result.rows != [] and !photos?(@view)}
      id={"#{@id}-rows"}
      result={@view.result}
      records={@records}
      team={@team}
      now={@now}
      maps_app={@maps_app}
      sorts={@view.sorts}
      sort={@view.sort}
      path_fn={@path_fn || (&sort_click/1)}
    />

    <.pagination :if={@view.page && @path_fn} class="my-4" paginated={@view.page} path_fn={@path_fn} />

    <.page_actions :if={@save_path} id={"#{@id}-report-actions"} class="mt-8">
      <:byline>
        This list is a report: save it as your own to change its columns, filters, and tiles.
      </:byline>
      <:action><.a id={"#{@id}-save-report"} navigate={@save_path}>Save as report</.a></:action>
      <:action :if={@csv_path}><.a id={"#{@id}-csv"} href={@csv_path}>Download CSV</.a></:action>
    </.page_actions>
    """
  end

  @doc "The controls' form: the search, each filter's pick, and the switch and sort it keeps."
  def controls_form(%View{} = view) do
    filters = Map.new(view.filters, &{&1.name, &1.picked})
    switch = if view.switch, do: %{view.switch.name => view.switch.picked}, else: %{}

    %{"q" => view.q, "sort" => view.sort}
    |> Map.merge(filters)
    |> Map.merge(switch)
    |> to_form(as: "values")
  end

  @doc """
  The page's path with `changes` made, `[{name, value}]` or a keyword list, leaving out
  what's at its default; `:clear` takes off the search, the filters, and the switch.
  """
  def path(%View{} = view, base, :clear) do
    controls = ["q", "page" | Enum.map(view.filters, & &1.name)]
    switch = if view.switch, do: [view.switch.name], else: []
    params = Map.drop(view.params, controls ++ switch)
    query(base, params, view.defaults)
  end

  def path(%View{} = view, base, changes) do
    params =
      Enum.reduce(changes, view.params, fn {k, v}, acc -> Map.put(acc, to_string(k), v) end)

    query(base, params, view.defaults)
  end

  defp query(base, params, defaults) do
    params = Map.reject(params, fn {name, value} -> default?(name, value, defaults) end)
    if params == %{}, do: base, else: base <> "?" <> Query.encode(params)
  end

  defp default?(_name, value, _defaults) when value in [nil, ""], do: true
  defp default?("page", value, _defaults), do: to_string(value) == "1"
  defp default?(name, value, defaults), do: Map.get(defaults, name) == to_string(value)

  @doc ~s(How many rows: "7 members" when the first column is a record, "12 rows" otherwise.)
  def count(%View{result: result, total: total}) do
    case result.columns do
      [%{type: {:record, kind}} | _] ->
        Format.count(total, one: "%d #{kind_name(kind)}", many: "%d #{kind_names(kind)}")

      [%{type: :photo} | _] ->
        Format.count(total, one: "%d member", many: "%d members")

      _other ->
        Format.count(total, one: "%d row", many: "%d rows")
    end
  end

  @doc ~s{The days a report's period ran over (#1137): "Dec 1, 2025 to Nov 30, 2026", or nil.}
  def dates(%View{period: {first, last}}), do: Format.date_span(first, last)
  def dates(%View{}), do: nil

  @doc ~s(A count with the period's days after it: "3 rows, Dec 1, 2025 to Nov 30, 2026".)
  def with_dates(count, %View{} = view) do
    case dates(view) do
      nil -> count
      dates -> "#{count}, #{dates}"
    end
  end

  defp photos?(%View{chart: chart}), do: match?(%{kind: :photos}, chart)

  defp kind_name(kind), do: Atom.to_string(kind)

  defp kind_names(:activity), do: "activities"
  defp kind_names(kind), do: kind_name(kind) <> "s"

  defp repeats?(%View{switch: nil}), do: false

  defp repeats?(%View{switch: switch, total: total}),
    do: Enum.any?(switch.tiles, &(&1.value == switch.picked and &1.count == total))

  # The switch rides in the form unless its menu shows it.
  defp hidden(form, view, switch_menu?) do
    switch = if view.switch && !switch_menu?, do: [form[view.switch.name]], else: []
    [form["sort"] | switch]
  end

  # A switch whose pick has no tile, such as All with no All tile, or several picks at
  # once, shows as a menu in the bar, first.
  defp switch_menu(%View{switch: nil}), do: nil

  defp switch_menu(%View{switch: switch}) do
    unless Enum.any?(switch.tiles, &(&1.value == switch.picked)),
      do: %{
        name: switch.name,
        label: switch.label,
        picked: switch.picked,
        default: switch.default,
        more: false,
        options: switch.options
      }
  end

  # A combobox's empty choice is All, so its options leave All out. A period has no All:
  # over 12 choices it's a combobox, and a select draws lines between its kinds (#1137).
  defp menu(%{period: true} = filter, _combobox) do
    if period_combobox?(filter.options),
      do: Map.put(filter, :type, "combobox"),
      else: Map.merge(filter, %{type: "select", options: period_lines(filter.options)})
  end

  defp menu(filter, combobox) do
    if filter.name in combobox or Map.get(filter, :combobox, false),
      do:
        Map.merge(filter, %{type: "combobox", options: List.keydelete(filter.options, "all", 1)}),
      else: Map.put(filter, :type, "select")
  end

  defp editor_menu(%{period: true} = filter), do: menu(filter, [])
  defp editor_menu(filter), do: Map.put(filter, :type, "select")

  defp field(form, %{type: "combobox", period: true} = filter), do: form[filter.name]

  defp field(form, %{type: "combobox"} = filter) do
    field = form[filter.name]
    if field.value == "all", do: %{field | value: ""}, else: field
  end

  defp field(form, filter), do: form[filter.name]

  # In the editor, a pick is an event the form takes.
  defp pick(name, value), do: JS.push("pick", value: %{name: name, value: value})

  defp sort_click(changes), do: pick("sort", Keyword.fetch!(changes, :sort))
end
