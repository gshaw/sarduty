defmodule Web.ActivityPhotoController do
  use Web, :controller

  alias App.Model.ActivityPhoto
  alias App.Operation.AddActivityPhotos
  alias App.Operation.LoadActivityPhoto

  # An activity photo's file (#1032): one URL for everyone on the team, as a member's
  # photo has. An accepted photo is anyone's on the team. A waiting one is a team
  # admin's, or the member's who added it, and not found for anyone else
  # (ActivityPhoto.find_visible!/4), so a team admin viewing as a member gets what the
  # member gets. `?size=` picks the file: `tile`, `show`, the default, or `original`.
  @sizes %{"tile" => :tile, "show" => :show, "original" => :original}

  def file(conn, %{"id" => activity_id, "photo_id" => id} = params) do
    size = Map.get(@sizes, params["size"] || "show")
    photo = find_photo!(conn.assigns, size && activity_id, id)

    case LoadActivityPhoto.call(photo, size) do
      {:ok, jpeg} ->
        conn
        |> put_resp_content_type("image/jpeg", nil)
        |> put_resp_header("cache-control", cache(photo))
        |> put_resp_header("x-content-type-options", "nosniff")
        |> send_resp(200, jpeg)

      :error ->
        send_resp(conn, :not_found, "")
    end
  end

  # Not found for a team with no activity photos, a size that is not one (a nil
  # `activity_id`), an id that is not a number, and a photo the person does not see.
  defp find_photo!(%{current_team: team} = assigns, activity_id, id) do
    found? = AddActivityPhotos.available?(team) and integer?(activity_id) and integer?(id)
    if !found?, do: raise(Web.Status.NotFound)

    viewer = %{team_admin?: assigns.team_admin?, member: assigns.current_member}
    ActivityPhoto.find_visible!(team, activity_id, id, viewer)
  end

  # An accepted photo's files never change under one URL, which carries when the photo
  # last changed (Web.ActivityPhoto.file_path/3), so a browser keeps them a day. Private: the
  # route needs a login. A waiting photo can be deleted at any time, so nothing keeps it.
  defp cache(%ActivityPhoto{status: :accepted}), do: "private, max-age=86400, immutable"
  defp cache(%ActivityPhoto{}), do: "private, no-store"

  defp integer?(id), do: is_binary(id) and match?({_integer, ""}, Integer.parse(id))
end
