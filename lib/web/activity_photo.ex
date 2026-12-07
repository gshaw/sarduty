defmodule Web.ActivityPhoto do
  @moduledoc """
  What the pages that show an activity's photos share (#1032): where a photo's file is,
  where it opens, who added it, and `tile/1`, the photo as a tile.
  """

  use Phoenix.Component

  use Phoenix.VerifiedRoutes,
    endpoint: Web.Endpoint,
    router: Web.Router,
    statics: Web.static_paths()

  alias App.Model.ActivityPhoto
  alias App.Model.Member
  alias App.Model.Team
  alias Service.Format

  @doc """
  One of the photo's files, for an `<img>` or a link: `:tile`, `:show`, or `:original`.
  The path carries when the photo last changed, so a browser that kept one file never
  shows it for another.
  """
  def file_path(%Team{} = team, %ActivityPhoto{} = photo, size)
      when size in [:tile, :show, :original] do
    version = DateTime.to_unix(photo.updated_at, :millisecond)

    ~p"/teams/#{team}/activities/#{photo.activity_id}/photos/#{photo.id}/file?#{[size: size, v: version]}"
  end

  @doc "The activity's Overview, where its photos are."
  def overview_path(%Team{} = team, activity_id), do: ~p"/teams/#{team}/activities/#{activity_id}"

  @doc "The Overview at its photos that wait, where Needs attention opens it."
  def waiting_path(%Team{} = team, activity_id),
    do: overview_path(team, activity_id) <> "#photos-waiting"

  @doc "The photo in the viewer, over its activity's Overview."
  def view_path(%Team{} = team, %ActivityPhoto{id: id, activity_id: activity_id}),
    do: ~p"/teams/#{team}/activities/#{activity_id}?#{[photo: id]}"

  @doc "Add photos, for an activity."
  def add_path(%Team{} = team, activity_id),
    do: ~p"/teams/#{team}/activities/#{activity_id}/photos/new"

  @doc """
  Who added the photo, as people read it: the member's name, or for a team admin with
  no member row, who their login is on the team (Member.name_for_user/3). Nil when
  neither is left. Needs `member` and `added_by_user` loaded.
  """
  def added_by(%ActivityPhoto{member: %Member{name: name}}, _team, _now), do: name

  def added_by(%ActivityPhoto{added_by_user: user}, %Team{} = team, now),
    do: Member.name_for_user(team, user, now)

  @doc """
  Who added the photo and on what day, for the viewer's facts: "Cameron Ruiz, Oct 28,
  2026", or the date alone when nobody is left to name.
  """
  def added_on(%ActivityPhoto{} = photo, %Team{} = team, now) do
    [added_by(photo, team, now), Format.date_short(photo.inserted_at, team.timezone)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(", ")
  end

  @doc """
  Who added the photo and when, under its tile: "Cameron Ruiz · Nov 4". The day alone,
  so it fits a tile's width: a photo is added within days of its activity, whose page
  says the year.
  """
  def added_text(%ActivityPhoto{} = photo, %Team{} = team, now) do
    [added_by(photo, team, now), Format.month_day(photo.inserted_at, team.timezone)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  @doc ~s(What the photo shows, for someone who cannot see it: "Photo from Cameron Ruiz".)
  def alt(%ActivityPhoto{} = photo, %Team{} = team, now) do
    case added_by(photo, team, now) do
      nil -> "Photo"
      name -> "Photo from #{name}"
    end
  end

  attr :id, :string, required: true
  attr :photo, ActivityPhoto, required: true
  attr :team, Team, required: true
  attr :alt, :string, required: true
  attr :size, :atom, default: :tile, values: [:tile, :show], doc: "`:show` for the large one"
  attr :src, :string, default: nil, doc: "the image in place of the photo's file, for /styles"
  slot :inner_block, doc: "what sits on the photo's corner, such as a check box"

  @doc """
  The photo as a tile, 3 wide by 2 tall, that opens the viewer over the Overview. The
  page keeps its place and its checked boxes under it.
  """
  def tile(assigns) do
    ~H"""
    <div id={@id} class="activity-photo-tile">
      <.link patch={view_path(@team, @photo)}>
        <img
          src={@src || file_path(@team, @photo, @size)}
          alt={@alt}
          width={@photo.width}
          height={@photo.height}
          loading="lazy"
          decoding="async"
        />
      </.link>
      {render_slot(@inner_block)}
    </div>
    """
  end
end
