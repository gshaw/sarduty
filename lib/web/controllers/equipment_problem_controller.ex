defmodule Web.EquipmentProblemController do
  use Web, :controller

  alias App.Adapter.FileStore
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentProblem
  alias App.Model.Team
  alias App.Repo

  # A Not in D4H problem's photo (#1224), for anyone on the team, as its check is.
  def photo(conn, %{"id" => id, "problem_id" => problem_id}) do
    team = conn.assigns.current_team
    if !Team.checklists?(team), do: raise(Web.Status.NotFound)
    item = EquipmentItem.find!(team, id)

    with %EquipmentProblem{} = problem <-
           Repo.get_by(EquipmentProblem,
             id: problem_id,
             equipment_item_id: item.id,
             team_id: team.id
           ),
         key when is_binary(key) <- EquipmentProblem.photo_key(problem),
         {:ok, bytes} <- FileStore.get(key) do
      file = %{body: bytes, content_type: "image/jpeg", filename: "photo.jpg", inline?: true}
      Web.FileResponse.send(conn, file, "private, no-store")
    else
      _gone -> send_resp(conn, :not_found, "")
    end
  end
end
