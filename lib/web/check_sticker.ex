defmodule Web.CheckSticker do
  @moduledoc """
  A checklist sticker's link (#407 R45): the run page's full address, which its QR code
  holds. Printed stickers hold it, so it never moves (docs/urls.md). Check several reads
  it back from here too, so the two can't drift.
  """

  use Web, :verified_routes

  alias App.Model.EquipmentItem
  alias App.Model.Team

  def url(%Team{} = team, %EquipmentItem{} = item),
    do: Web.Endpoint.url() <> ~p"/teams/#{team}/equipment/#{item}/checks/new"
end
