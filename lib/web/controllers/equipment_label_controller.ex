defmodule Web.EquipmentLabelController do
  use Web, :controller

  alias App.Model.EquipmentLabelRun
  alias App.Operation.DrawLabels

  def pdf(conn, %{"id" => id}) do
    team = conn.assigns.current_team
    run = EquipmentLabelRun.find!(team, id)
    {:ok, pdf} = DrawLabels.call(team, EquipmentLabelRun.codes(run))

    send_download(conn, {:binary, pdf},
      filename: "#{team.subdomain}-labels-#{List.first(EquipmentLabelRun.codes(run))}.pdf",
      content_type: "application/pdf"
    )
  end
end
