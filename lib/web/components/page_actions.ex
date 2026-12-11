defmodule Web.Components.PageActions do
  @moduledoc """
  The actions under a title or a heading, in one row from the leading edge (#784). Green
  only for an Add that adds the row right here without leaving the page, such as a picker
  and its Add. Everything that opens a page is an arrow link, Adds included, with an Add
  first: Add item, then Equipment settings. Nothing sits beside a title or a heading, so
  this row is where their actions go. A page about one record with no sidebar, such as a
  report, has only links, after a byline when it has one. A list on the report engine ends
  with the same line (ReportPage). See /styles/page-actions and /styles/page-slots.
  """
  use Web, :function_component

  attr :id, :string, required: true
  attr :class, :any, default: nil
  slot :byline, doc: "who made the page's record and when, or what the page is, in hint text"

  slot :add,
    doc: "the one green button that adds a row to the table under it without leaving the page"

  slot :action,
    doc:
      "one arrow link each, an Add that opens a page first, then the Actions order (ActionOrderTest)"

  def page_actions(assigns) do
    ~H"""
    <div
      :if={@byline != [] or @add != [] or @action != []}
      id={@id}
      class={["page-actions", @class]}
    >
      <p :for={byline <- @byline} class="hint">{render_slot(byline)}</p>
      <div :if={@add != [] or @action != []} class="page-actions-row">
        {render_slot(@add)}
        <ul :if={@action != []} class="page-actions-list">
          <li :for={action <- @action}>{render_slot(action)}</li>
        </ul>
      </div>
    </div>
    """
  end
end
