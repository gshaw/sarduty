defmodule App.Operation.ShowPhotoFirst do
  @moduledoc """
  A team admin picks the photo that leads an activity's Overview (#1032): Show first.
  One photo on an activity at most, so picking another moves it. Without a pick the
  photo added first leads.
  """

  import Ecto.Query

  alias App.Model.ActivityPhoto
  alias App.Repo

  @doc """
  Shows the photo first on its activity. `{:ok, photo}`, or `{:error, :waiting}` for a
  photo no team admin has accepted, which the team does not see yet. The photo is read
  again through its team, since the page may hold an older one, and the pick and the
  one it takes the place of change together.
  """
  def call(%ActivityPhoto{id: id, team_id: team_id}, %DateTime{} = now) do
    Repo.transaction(fn ->
      case Repo.get_by!(ActivityPhoto, id: id, team_id: team_id) do
        %ActivityPhoto{status: :accepted} = photo -> show_first(photo, now)
        _waiting -> Repo.rollback(:waiting)
      end
    end)
  end

  defp show_first(photo, now) do
    ActivityPhoto
    |> where([p], p.team_id == ^photo.team_id and p.activity_id == ^photo.activity_id)
    |> where([p], not is_nil(p.featured_at) and p.id != ^photo.id)
    |> Repo.update_all(set: [featured_at: nil, updated_at: now])

    photo |> Ecto.Changeset.change(featured_at: now) |> Repo.update!()
  end
end
