defmodule Web.EquipmentBatchPhotoController do
  use Web, :controller

  alias App.Adapter.FileStore
  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentBatchPhoto
  alias App.Repo

  # A photo in an equipment batch (#1224), for the batch's crew and the team's admins,
  # once the virus check clears it and until D4H has it.
  def show(conn, %{"batch_id" => batch_id, "id" => id} = params) do
    with %EquipmentBatch{} = batch <- open(conn.assigns, batch_id),
         %EquipmentBatchPhoto{state: :ready} = photo <-
           Repo.get_by(EquipmentBatchPhoto,
             id: id,
             equipment_batch_id: batch.id,
             team_id: batch.team_id
           ),
         {:ok, bytes} <- photo |> EquipmentBatchPhoto.key(size(params)) |> FileStore.get() do
      file = %{body: bytes, content_type: "image/jpeg", filename: "photo.jpg", inline?: true}
      Web.FileResponse.send(conn, file, "private, no-store")
    else
      _gone -> raise Web.Status.NotFound
    end
  end

  defp open(assigns, batch_id) do
    who = %{
      user: assigns.current_user,
      member: assigns.current_member,
      team_admin?: assigns.team_admin?,
      viewing_as: assigns.viewing_as
    }

    EquipmentBatch.open(assigns.current_team, who, batch_id)
  end

  defp size(%{"size" => "show"}), do: :show
  defp size(_tile), do: :tile
end
