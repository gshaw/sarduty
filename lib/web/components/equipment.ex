defmodule Web.Components.Equipment do
  @moduledoc """
  Equipment's shared pieces (#490): the table of what a member holds, shown on their
  Equipment tab, on Your membership, and in Equipment's member place, and the items of a
  brand, place, or category on its page in Equipment settings (#1149), and of a model.
  """

  use Web, :function_component

  import Web.Components.Columns
  import Web.Components.Table

  alias App.Model.EquipmentItem

  attr :id, :string, required: true

  attr :rows, :list,
    required: true,
    doc: "from EquipmentList.held_rows/1, kits then their contents"

  attr :team, :map, required: true
  attr :status, :boolean, default: true, doc: "false where a tile already names the status"
  attr :count, :boolean, default: true, doc: "false under a filter bar, which counts the items"

  @doc """
  The items a member holds. Where says what an item is inside, and goes when nothing is
  inside another item.
  """
  def held_table(assigns) do
    assigns = assign(assigns, :where?, Enum.any?(assigns.rows, &(&1.containers != [])))

    ~H"""
    <.row_count :if={@count} count={length(@rows)} noun="items" id={"#{@id}-count"} />
    <.table id={@id} rows={@rows} row_id={&"#{@id}-#{&1.item.id}"} class="table-striped">
      <:col :let={row} label="Item">
        <.item_cell item={row.item} team={@team} status={@status} />
      </:col>
      <:col :let={row} label="Model">{EquipmentItem.model_label(row.item)}</:col>
      <:col :let={row} :if={@where?} label="Where">
        <.where_cell row={row} team={@team} under={:holder} />
      </:col>
      <:col :let={row} label="Category">{row.item.kind}</:col>
      <:col :let={row} label="Barcode" class="w-px whitespace-nowrap">{row.item.barcode}</:col>
      <:col :let={row} label="Expires" class="w-px whitespace-nowrap">
        <.expires_cell value={row.item.expires_at} timezone={@team.timezone} />
      </:col>
    </.table>
    """
  end

  attr :id, :string, required: true
  attr :rows, :list, required: true, doc: "EquipmentList rows"
  attr :team, :map, required: true

  attr :model, :boolean,
    default: true,
    doc: "false on a model's page, whose title and sidebar say the model and category"

  attr :under, :atom, default: nil, doc: ":place on a place's page, whose title names it"
  attr :team_admin?, :boolean, default: false

  @doc "The items of a brand, place, category, or model, with where each is."
  def items_table(assigns) do
    ~H"""
    <.row_count count={length(@rows)} noun="items" id={"#{@id}-count"} />
    <.table id={@id} rows={@rows} row_id={&"#{@id}-#{&1.item.id}"} class="table-striped">
      <:col :let={row} label="Item"><.item_cell item={row.item} team={@team} /></:col>
      <:col :let={row} :if={@model} label="Model">{EquipmentItem.model_label(row.item)}</:col>
      <:col :let={row} label="Where">
        <.where_cell row={row} team={@team} under={@under} team_admin?={@team_admin?} />
      </:col>
      <:col :let={row} :if={@model} label="Category">{row.item.kind}</:col>
    </.table>
    """
  end
end
