defmodule Web.Components.Table do
  use Phoenix.Component

  import Web.Components.A

  alias Service.StringHelpers

  @doc ~S"""
  Renders a table with generic styling.

  ## Examples

      <.table id="users" rows={@users}>
        <:col :let={user} label="id"><%= user.id %></:col>
        <:col :let={user} label="username"><%= user.username %></:col>
      </.table>
  """
  attr :id, :string, required: true
  attr :rows, :list, default: [], doc: "the rows, or none with `groups`"

  attr :groups, :list,
    default: nil,
    doc: """
    rows in groups, `[%{id:, title:, rows:}]`, each under a title row in its own tbody
    (`id-group-id`). `muted: true` greys a group, such as expired ones. With two or more,
    each title row collapses its group, and `collapse_all/1` does every group.
    """

  attr :collapsed, :boolean,
    default: false,
    doc: "the groups open collapsed, for a long list nobody has searched or filtered"

  attr :row_id, :any, default: nil, doc: "the function for generating the row id"

  attr :row_class, :any,
    default: nil,
    doc: ~s(a function from a row to its class, such as "is-muted" to grey it)

  attr :row_item, :any,
    default: &Function.identity/1,
    doc: "the function for mapping each row before calling the :col and :action slots"

  attr :class, :string, default: nil
  attr :sort, :string, default: nil
  attr :path_fn, :any, default: nil

  slot :col, required: true do
    attr :label, :string
    attr :class, :string
    attr :align, :string, values: ["left", "right"]
    attr :sorts, :list

    attr :select_all, :boolean,
      doc: "a header checkbox that checks or unchecks every checkbox in the column"

    attr :fit, :list,
      doc: """
      the column's longest values, as text or as its own cells rendered, for a short
      column, such as a reply or a date. The column is always as wide as the longest, and
      the rest of the width goes to the columns without one, so a filter that changes the
      rows never moves a column. See /styles/table#fit.
      """
  end

  slot :header_row

  def table(assigns) do
    assigns =
      with %{rows: %Phoenix.LiveView.LiveStream{}} <- assigns do
        assign(assigns, row_id: assigns.row_id || fn {id, _item} -> id end)
      end

    toggles? = length(assigns.groups || []) > 1
    assigns = assign(assigns, toggles?: toggles?, collapsed?: toggles? and assigns.collapsed)

    ~H"""
    <div class="table-wrap">
      <table
        id={@groups && @id}
        class={["table", @class]}
        phx-hook={@groups && "TableGroups"}
        data-collapsed={@groups && to_string(@collapsed)}
      >
        <thead>
          <tr :if={@header_row != []} class="table-header-row">
            {render_slot(@header_row)}
          </tr>
          <tr>
            <.table_header
              :for={col <- @col}
              label={col[:label]}
              class={col[:class]}
              align={col[:align]}
              sorts={col[:sorts]}
              sort={@sort}
              path_fn={@path_fn}
              select_all={col[:select_all] && "#{@id}-select-all"}
              fit={col[:fit]}
            />
          </tr>
        </thead>
        <tbody :if={!@groups} id={@id}>
          <.table_row
            :for={row <- @rows}
            row={row}
            col={@col}
            row_id={@row_id}
            row_class={@row_class}
            row_item={@row_item}
          />
        </tbody>
        <tbody
          :for={group <- @groups || []}
          id={"#{@id}-#{group.id}"}
          class={[group[:muted] && "is-muted", @collapsed? && "is-collapsed"]}
        >
          <tr class="table-group-row">
            <th colspan={length(@col)} scope="rowgroup">
              <button
                :if={@toggles?}
                type="button"
                class="table-group-toggle"
                aria-expanded={to_string(!@collapsed?)}
                aria-controls={"#{@id}-#{group.id}"}
              >
                <span class="icon icon-chevron-down icon-sm" />{group.title}
              </button>
              {if !@toggles?, do: group.title}
            </th>
          </tr>
          <.table_row
            :for={row <- group.rows}
            row={row}
            col={@col}
            row_id={@row_id}
            row_class={@row_class}
            row_item={@row_item}
          />
        </tbody>
      </table>
    </div>
    """
  end

  attr :table, :string, required: true, doc: "the grouped table's id"
  attr :collapsed, :boolean, default: false, doc: "as the table's"

  @doc """
  Collapses every group of a grouped table, or expands them once all are collapsed. It is
  last on the line above the table, after the count, such as the filter bar's `summary_end`.
  """
  def collapse_all(assigns) do
    ~H"""
    <button
      type="button"
      class="link collapse-all"
      data-collapse-all={@table}
      data-all-collapsed={to_string(@collapsed)}
      phx-click={Phoenix.LiveView.JS.dispatch("table-groups:all", to: "##{@table}")}
    >
      <span class="collapse-all-collapse">Collapse all</span><span class="collapse-all-expand">Expand all</span>
    </button>
    """
  end

  attr :count, :integer, required: true, doc: "the rows the table or list shows"
  attr :noun, :string, required: true, doc: ~s(what the rows are, plural: "activities")
  attr :id, :string, default: nil

  @doc """
  The count over a table or list of 6 rows or more, "14 activities", directly above it
  in quiet text, so it never reads as a second heading. A shorter one gets nothing: its
  rows are the count. Headings carry no number. See /styles/table#count.
  """
  def row_count(assigns) do
    ~H"""
    <div :if={@count >= 6} class="table-summary" id={@id}>
      <span class="table-summary-count">{Service.Format.number(@count)} {@noun}</span>
    </div>
    """
  end

  attr :row, :any, required: true
  attr :col, :list, required: true
  attr :row_id, :any, required: true
  attr :row_class, :any, required: true
  attr :row_item, :any, required: true

  defp table_row(assigns) do
    ~H"""
    <tr id={@row_id && @row_id.(@row)} class={@row_class && @row_class.(@row)}>
      <td
        :for={col <- @col}
        data-label={col[:label]}
        class={[
          Map.get(col, :class),
          col[:fit] && "col-fit",
          if(Map.get(col, :align) == "right", do: "text-right", else: nil)
        ]}
      >
        {render_slot(col, @row_item.(@row))}
      </td>
    </tr>
    """
  end

  attr :label, :string, default: nil
  attr :class, :string, default: nil
  attr :align, :string, default: nil, values: [nil, "left", "right"]

  attr :sorts, :list,
    default: nil,
    doc: ~s(the column's {suffix, sort} pairs, such as [{"↓", "date-"}, {"↑", "date"}])

  attr :sort, :string, default: nil, doc: "the sort the table has now"

  attr :path_fn, :any,
    default: nil,
    doc: "the list's path with the sort changed, or a `JS` command a click runs, as a form does"

  attr :select_all, :string, default: nil, doc: "the id of the column's select all checkbox"
  attr :fit, :list, default: nil, doc: "the column's longest values, unseen, which set its width"

  # Starts checked, as review lists start with every row checked, until the hook syncs it.
  # After that only the hook sets it: phx-update="ignore" stops a patch, such as a save's,
  # putting the starting check back while the rows below are unchecked.
  def table_header(%{select_all: id} = assigns) when is_binary(id) do
    ~H"""
    <th class={@class}>
      <input
        type="checkbox"
        id={@select_all}
        phx-hook="SelectAll"
        phx-update="ignore"
        aria-label="Select all"
        checked
      />
    </th>
    """
  end

  def table_header(%{sorts: nil} = assigns) do
    ~H"""
    <th class={[@class, @fit && "col-fit", @align == "right" && "text-right"]}>
      {@label}<.fit_sizer fit={@fit} />
    </th>
    """
  end

  def table_header(assigns) do
    header = sort_header(assigns.sorts, assigns.sort)
    target = if header.link?, do: assigns.path_fn.(page: 1, sort: header.next_sort)
    assigns = assign(assigns, header: header, target: target)

    ~H"""
    <th
      class={[@class, @fit && "col-fit", @align == "right" && "text-right"]}
      aria-sort={@header.aria_sort}
    >
      <.a
        :if={is_binary(@target)}
        kind={:custom}
        class="w-full inline-block"
        navigate={@target}
      ><.sort_header_content label={@label} header={@header} align={@align} /></.a>
      <.link
        :if={is_struct(@target, Phoenix.LiveView.JS)}
        class="w-full inline-block"
        phx-click={@target}
      ><.sort_header_content label={@label} header={@header} align={@align} /></.link>
      <.sort_header_content :if={!@header.link?} label={@label} header={@header} align={@align} />
      <.fit_sizer fit={@fit} />
    </th>
    """
  end

  attr :fit, :list, default: nil

  # A fitted column's longest values, each a line with no height and nothing to see or
  # read, so the column is as wide as the widest of them.
  defp fit_sizer(assigns) do
    ~H"""
    <span :for={value <- @fit || []} class="col-fit-sizer" aria-hidden="true">{value}</span>
    """
  end

  @doc """
  Works out a sortable column header from its `{suffix, sort}` pairs and the table's sort.

  A column the table isn't sorted by links to its first sort, with a faded suffix: its
  arrow, or ⇅ when it sorts both ways. The sorted column shows its arrow, sets `aria-sort`,
  and links to its other sort, or isn't a link when it sorts one way only.
  """
  def sort_header(sorts, sort) do
    case List.keyfind(sorts, sort, 1) do
      nil ->
        [{suffix, first_sort} | _] = sorts
        suffix = if length(sorts) == 1, do: suffix, else: "⇅"
        %{suffix: suffix, current?: false, link?: true, next_sort: first_sort, aria_sort: nil}

      {suffix, _sort} ->
        next_sort = next_sort(sorts, sort)

        %{
          suffix: suffix,
          current?: true,
          link?: next_sort != nil,
          next_sort: next_sort,
          aria_sort: aria_sort(suffix)
        }
    end
  end

  defp next_sort([_only], _sort), do: nil
  defp next_sort([{_, sort}, {_, other}], sort), do: other
  defp next_sort([{_, other}, _], _sort), do: other

  defp aria_sort("↑"), do: "ascending"
  defp aria_sort("↓"), do: "descending"

  attr :label, :string, required: true
  attr :header, :map, required: true
  attr :align, :string, default: nil

  defp sort_header_content(assigns) do
    ~H"""
    <%= if @align == "right" do %>
      <span class={["sort-suffix", @header.current? && "is-current"]}>{@header.suffix}</span>{StringHelpers.no_break_space()}{@label}
    <% else %>
      {@label}{StringHelpers.no_break_space()}<span class={[
        "sort-suffix",
        @header.current? && "is-current"
      ]}>{@header.suffix}</span>
    <% end %>
    """
  end
end
