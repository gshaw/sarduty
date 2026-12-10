defmodule Web.Components.GridOrList do
  @moduledoc """
  Two links that show a list as a grid of pictures or as a table (#1184). See
  /styles/grid-or-list.
  """
  use Phoenix.Component

  import Web.Components.Core, only: [icon: 1]

  @doc """
  Renders Grid and List, the current one marked. Each is a link to the list's address
  with that view, so the choice rides in the address and the back button undoes it.

  ## Examples

      <.grid_or_list id="files-view" grid={~p"/…"} list={~p"/…?view=list"} current={:grid} />
  """
  attr :id, :string, required: true
  attr :grid, :string, required: true, doc: "the list's address as a grid"
  attr :list, :string, required: true, doc: "the list's address as a table"
  attr :current, :atom, required: true, values: [:grid, :list]

  def grid_or_list(assigns) do
    ~H"""
    <nav id={@id} class="grid-or-list" aria-label="Show as">
      <.link id={"#{@id}-grid"} patch={@grid} aria-current={@current == :grid && "page"}>
        <.icon name="layout-grid" size={:sm} />Grid
      </.link>
      <.link id={"#{@id}-list"} patch={@list} aria-current={@current == :list && "page"}>
        <.icon name="list" size={:sm} />List
      </.link>
    </nav>
    """
  end
end
