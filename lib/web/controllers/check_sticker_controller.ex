defmodule Web.CheckStickerController do
  use Web, :controller

  alias App.Model.Checklist
  alias App.Model.EquipmentItem
  alias App.Model.Team
  alias App.Operation.DrawStickers

  @doc "Print sticker (#407 R44): one item's, on the first label, while a checklist covers it."
  def item(conn, %{"id" => id}) do
    team = checklists_team!(conn)
    item = EquipmentItem.find!(team, id)
    if Checklist.covering(item) == [], do: raise(Web.Status.NotFound)

    send_pdf(conn, team, [item], "#{team.subdomain}-sticker-#{item.id}.pdf")
  end

  @doc "Print stickers: every item a checklist covers, once each, A to Z."
  def index(conn, _params) do
    team = checklists_team!(conn)
    send_pdf(conn, team, DrawStickers.covered(team), "#{team.subdomain}-stickers.pdf")
  end

  defp checklists_team!(conn) do
    team = conn.assigns.current_team
    if Team.checklists?(team), do: team, else: raise(Web.Status.NotFound)
  end

  defp send_pdf(conn, team, items, filename) do
    {:ok, pdf} = DrawStickers.call(team, items)
    send_download(conn, {:binary, pdf}, filename: filename, content_type: "application/pdf")
  end
end
