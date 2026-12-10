defmodule Web.Components.FilterBar do
  @moduledoc """
  The search and filters above a long list (#350). See /styles/filter-bar.
  """
  use Phoenix.Component

  import Web.Components.Core

  alias Phoenix.LiveView.JS

  @doc """
  Renders a search box and menus above a list, then a line with the count. The line
  starts at the table's leading edge and reads as one phrase, "212 activities" or
  "1–50 of 212 activities" when the list pages, then Clear filters.

  On a wide screen the menus sit in one row, each with its label inside, and a menu not
  at its default turns blue. A page with many menus marks the less common ones `more`:
  they wait behind a More filters button until one is on, so the row doesn't wrap. On a phone a Filters button shows them, and the filters that
  are on show as chips that remove them. The list's column headers sort it, so the bar has
  no sort menu: put the sort in `hidden` so a change keeps it.

  Under a stat switch, set `repeats`: the current tile counts the search and filters too
  (#935), so the line leaves out the count and keeps any total, Clear, and the rows a
  page shows, "1–50 of 212".

  A menu of periods can have From and To date boxes after it (`dates`), and the line can
  say which days the list covers after the count (`dates` on the bar), as a report's
  Period does (#1137).

  ## Examples

      <.filter_bar
        for={@form}
        id="activity_filter_form"
        count="212 activities"
        clear={@path_fn.(:all)}
        path_fn={@path_fn}
        page={@paginated}
        hidden={[@form[:sort]]}
      >
        <:search field={@form[:q]} />
        <:filter field={@form[:activity]} label="Kind" options={kinds()} default="all" />
      </.filter_bar>
  """
  attr :for, :any, required: true, doc: "the filter form, from to_form/2"
  attr :id, :string, required: true, doc: "the form's id"
  attr :count, :string, required: true, doc: "what the list shows, such as \"212 activities\""
  attr :total, :string, default: nil, doc: "a total after the count, such as \"40 hours total\""

  attr :dates, :string,
    default: nil,
    doc: "the days the list covers, after the count: \"Dec 1, 2025 to Nov 30, 2026\""

  attr :repeats, :boolean,
    default: false,
    doc: "the count is the stat switch's current one, so the line under the bar leaves it out"

  attr :clear, :string, default: nil, doc: "the list's path with no filters or search"

  attr :path_fn, :any,
    default: nil,
    doc: "builds the list's path with some options changed, for a chip that removes one"

  attr :page, App.Page, default: nil, doc: "the page shown, when the list pages"
  attr :hidden, :list, default: [], doc: "fields the form keeps but doesn't show, such as sort"
  attr :rest, :global, doc: "more attributes for the form"

  slot :summary_end,
    doc: "last on the line under the bar, such as a grouped table's Collapse all"

  slot :search do
    attr :field, Phoenix.HTML.FormField, required: true
    attr :placeholder, :string
  end

  slot :filter do
    attr :field, Phoenix.HTML.FormField, required: true
    attr :label, :string, required: true
    attr :options, :list, required: true
    attr :default, :string, required: true, doc: "the value that filters nothing"

    attr :type, :string,
      values: ["select", "combobox"],
      doc:
        "a select becomes a combobox by itself past 12 options; combobox is always one, with All as its empty option and a default of \"\""

    attr :more, :boolean,
      doc: "behind More filters on a wide screen while at its default; on a phone, as any"

    attr :dates, :list,
      doc: "date boxes after the menu, each `%{id, name, label, value, min, max}`"
  end

  def filter_bar(assigns) do
    filters = Enum.map(assigns.filter, &mark/1)

    on = Enum.filter(filters, & &1.on?)
    searching? = Enum.any?(assigns.search, &(blank(&1.field.value) != ""))

    assigns =
      assign(assigns,
        filters: filters,
        on: on,
        clear?: assigns.clear != nil and (on != [] or searching?),
        clear_label: if(on == [], do: "Clear search", else: "Clear filters"),
        shown: shown(assigns.count, assigns.page, assigns.repeats),
        toggle: JS.toggle_class("is-open", to: "##{assigns.id}"),
        more?: Enum.any?(filters, & &1.more?)
      )

    ~H"""
    <.filter_form for={@for} id={@id} class="filter-bar" {@rest}>
      <input :for={field <- @hidden} type="hidden" name={field.name} value={field.value} />
      <div :for={search <- @search} class="filter-bar-search">
        <.icon name="search" class="filter-bar-search-icon" />
        <input
          type="search"
          id={search.field.id}
          name={search.field.name}
          value={search.field.value}
          placeholder={search[:placeholder] || "Search"}
          aria-label="Search"
          phx-debounce="300"
        />
      </div>
      <button
        :if={@filters != []}
        type="button"
        class="btn filter-bar-toggle"
        aria-controls={"#{@id}-menus"}
        aria-expanded="false"
        phx-click={@toggle |> JS.toggle_attribute({"aria-expanded", "true", "false"})}
      >
        <.icon name="funnel" />Filters
        <span :if={@on != []} class="filter-bar-count">{length(@on)}</span>
      </button>
      <div :if={@filters != []} id={"#{@id}-menus"} class="filter-bar-menus">
        <%= for filter <- @filters do %>
          <.filter_menu
            id={filter.field.id}
            name={filter.field.name}
            label={filter.label}
            options={filter.options}
            value={filter.field.value}
            on={filter.on?}
            more={filter.more?}
            combobox={filter[:type] == "combobox"}
          />
          <div :for={box <- filter[:dates] || []} class="filter-menu filter-menu-date">
            <label for={box.id} class="filter-menu-label">{box.label}</label>
            <input
              type="date"
              id={box.id}
              name={box.name}
              value={box.value}
              min={box.min}
              max={box.max}
            />
          </div>
        <% end %>
        <button
          :if={@more?}
          type="button"
          id={"#{@id}-more"}
          class="btn filter-bar-more"
          aria-expanded="false"
          phx-click={
            JS.toggle_class("is-more-open", to: "##{@id}")
            |> JS.toggle_attribute({"aria-expanded", "true", "false"})
          }
        >
          More filters <.icon name="chevron-down" />
        </button>
        <div class="filter-bar-done">
          <.link :if={@clear?} patch={@clear} class="link">Clear filters</.link>
          <button
            type="button"
            class="btn btn-primary"
            phx-click={
              @toggle
              |> JS.set_attribute({"aria-expanded", "false"}, to: "##{@id} .filter-bar-toggle")
            }
          >
            Show {@count}
          </button>
        </div>
      </div>
    </.filter_form>

    <div :if={@on != [] and @path_fn} class="filter-bar-chips">
      <.link
        :for={filter <- @on}
        patch={@path_fn.(remove(filter, @page))}
        class="chip"
        aria-label={"Remove filter #{filter.label}: #{option_label(filter)}"}
      >
        <span class="text-text-muted">{filter.label}</span>
        {option_label(filter)}
        <.icon name="x" size={:sm} />
      </.link>
    </div>

    <div
      :if={@shown || @dates || @total || @clear? || @summary_end != []}
      class="table-summary"
      id={"#{@id}-summary"}
    >
      <span :if={@shown || @dates || @total}>
        <span :if={@shown} class={if !@repeats, do: "table-summary-count"}>{@shown}</span><span
          :if={@dates}
          id={"#{@id}-dates"}
        >{@shown && ", "}{@dates}</span>
        <span :if={@total}>{(@shown || @dates) && "· "}{@total}</span>
      </span>
      <.link :if={@clear?} patch={@clear} class="link">{@clear_label}</.link>
      {render_slot(@summary_end)}
    </div>
    """
  end

  defp paged?(page), do: page != nil and page.total_pages > 1

  # The count as one phrase: "212 activities", or "1–50 of 212 activities" when the list
  # pages. Under a stat switch the tile has the noun, so it is "1–50 of 212" or nothing.
  defp shown(count, page, repeats) do
    cond do
      paged?(page) and repeats -> range(page)
      paged?(page) -> "#{rows(page)} of #{count}"
      repeats -> nil
      true -> count
    end
  end

  @doc """
  One menu with its label inside it, as the bar draws each filter. A page uses it for a
  choice of its own outside a bar, such as the year of a member's page.

  Past 12 options it is the combobox, by itself (`Core.long_list?/1`); `combobox` makes
  it one always, with All as its empty choice, so its options leave All out. See
  /styles/forms#select.

  ## Examples

      <.filter_menu id="year" name="year" label="Year" options={@years} value={@year} />
  """
  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :options, :list, required: true
  attr :value, :any, default: nil
  attr :on, :boolean, default: false, doc: "not at its default, so it shows blue"
  attr :more, :boolean, default: false, doc: "behind More filters on a wide screen"
  attr :combobox, :boolean, default: false, doc: "always a combobox, whose empty choice is All"

  def filter_menu(assigns) do
    box =
      cond do
        assigns.combobox -> combobox_for([{"All", ""} | assigns.options], nil)
        long_list?(assigns.options) -> combobox_for(assigns.options, nil)
        true -> nil
      end

    assigns = assign(assigns, box: box, value: blank(assigns.value))

    ~H"""
    <div class={[
      "filter-menu",
      @box && "filter-menu-combobox",
      @on && "is-on",
      @more && "is-more"
    ]}>
      <label for={@id} class="filter-menu-label">{@label}</label>
      <.combobox
        :if={@box}
        id={@id}
        name={@name}
        value={@value}
        options={@box.options}
        prompt={@box.prompt}
        placeholder={@box.placeholder || "Type to search"}
        clearable={@box.clearable}
        keep_pick
      />
      <select :if={!@box} id={@id} name={@name}>
        {Phoenix.HTML.Form.options_for_select(@options, @value)}
      </select>
    </div>
    """
  end

  # A `more` filter waits behind More filters only while it filters nothing.
  defp mark(filter) do
    on? = on?(filter)

    Map.merge(filter, %{on?: on?, more?: filter[:more] == true and not on?})
  end

  defp on?(filter), do: blank(filter.field.value) not in ["", filter.default]

  defp blank(nil), do: ""
  defp blank(value), do: to_string(value)

  # The options with the filter's default taken off, and the first page, since the old
  # page may be past the end of a longer list.
  defp remove(filter, page) do
    [{filter.field.field, filter.default}] ++ if(page, do: [page: 1], else: [])
  end

  defp option_label(filter), do: option_label(filter.options, blank(filter.field.value))

  defp option_label(options, value) do
    Enum.find_value(options, value, fn
      {label, option} -> to_string(option) == value && label
      option -> to_string(option) == value && option
    end)
  end

  @doc "The rows a page shows, out of them all: \"51–100 of 1,912\"."
  def range(%App.Page{} = page),
    do: "#{rows(page)} of #{Service.Format.number(page.total_entries)}"

  defp rows(%App.Page{} = page) do
    first = (page.page_number - 1) * page.page_size + 1
    last = min(page.page_number * page.page_size, page.total_entries)
    "#{Service.Format.number(first)}–#{Service.Format.number(last)}"
  end
end
