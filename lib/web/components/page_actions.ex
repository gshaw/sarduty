defmodule Web.Components.PageActions do
  @moduledoc """
  The actions under a title or a heading, in one row of buttons from the leading edge
  (#784). Nothing sits beside a title or a heading, so this row is where their actions go.

  The first action row above a page's content gets a blue first button, unless the page
  already has a blue or green button. Every other action is gray. Green adds the row in
  place. The page says which row is first with `primary`, and the row colours its
  buttons:

  - An `<:add>` is the one green button that adds a row without leaving the page, such as
    Add to group's picker. A row with one has no blue.
  - A `foot` row, at the end of a list (ReportPage), is always gray.
  - An action that leaves the app (`kind={:external}`) is gray, with the external icon.
  - Delete and Archive (`kind={:destructive}`) are gray and last; their confirm dialog
    has the red button.

  A page about one record with no sidebar, such as a report, puts its byline first. See
  /styles/page-actions and /styles/page-slots.
  """
  use Web, :function_component

  attr :id, :string, required: true
  attr :class, :any, default: nil

  attr :primary, :boolean,
    default: false,
    doc:
      "the first action row above the page's content, on a page with no blue or green button of its own: its first action is blue"

  attr :foot, :boolean, default: false, doc: "a row at the foot of a list: always gray"
  slot :byline, doc: "who made the page's record and when, or what the page is, in hint text"

  slot :add,
    doc: "the one green button that adds a row to the table under it without leaving the page"

  slot :note, doc: "a hint under the row, such as how many files an Add takes"

  slot :action,
    doc: "one button each, an Add first, then the Actions order (ActionOrderTest), Delete last" do
    attr :id, :string, required: true
    attr :navigate, :string, doc: "a page in the app"
    attr :href, :string, doc: "a download, or with `kind={:external}` a page outside the app"
    attr :"phx-click", :string, doc: "an event on this page, with its data-confirm if it asks"
    attr :"phx-disable-with", :string
    attr :"data-confirm", :string
    attr :"data-confirm-button", :string
    attr :disabled, :boolean, doc: "for a team admin viewing as a member"

    attr :kind, :atom,
      values: [:external, :destructive],
      doc: "`:external` leaves the app; `:destructive` deletes or archives the record"
  end

  def page_actions(assigns) do
    assigns = assign(assigns, :buttons, buttons(assigns))

    ~H"""
    <div
      :if={@byline != [] or @add != [] or @action != []}
      id={@id}
      class={["page-actions", @class]}
    >
      <p :for={byline <- @byline} class="hint">{render_slot(byline)}</p>
      <div :if={@add != [] or @action != []} class="page-actions-row">
        {render_slot(@add)}
        <.button
          :for={{action, variant, rest} <- @buttons}
          id={action.id}
          navigate={action[:navigate]}
          href={action[:href]}
          variant={variant}
          {rest}
        >
          {render_slot(action)}<.icon
            :if={action[:kind] == :external}
            name="external-link"
            size={:sm}
          />
        </.button>
      </div>
      <p :for={note <- @note} class="hint page-actions-note">{render_slot(note)}</p>
    </div>
    """
  end

  @button_keys [:__slot__, :inner_block, :id, :navigate, :href, :kind]

  defp buttons(%{action: actions} = assigns) do
    blue? = assigns.primary and not assigns.foot and assigns.add == []

    actions
    |> Enum.with_index()
    |> Enum.map(fn {action, index} ->
      variant =
        if blue? and index == 0 and action[:kind] == nil, do: :primary, else: :secondary

      {action, variant, rest(action)}
    end)
  end

  defp rest(action) do
    rest = Map.drop(action, @button_keys)

    case action[:kind] do
      :external -> Map.put(rest, :target, "_blank")
      :destructive -> Map.put(rest, :"data-confirm-danger", true)
      nil -> rest
    end
  end
end
