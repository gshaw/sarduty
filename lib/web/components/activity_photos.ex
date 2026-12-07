defmodule Web.Components.ActivityPhotos do
  @moduledoc """
  An activity's photos on its Overview (#1032), in the map's spot. Photos have no page
  and no tab of their own:

  - `photos/1`, up to 3 of the photos the team sees, the first one large.
  - `links/1`, "All 12 photos", which opens the viewer at the first, and Add photos.
  - `waiting/1`, a team admin's: the photos that wait, checked, with Accept and Delete.
  - `own_waiting/1`, a member's: their own photos that wait, with Delete.
  - `viewer/1`, one photo over the page, with Previous and Next and its actions.

  Web.ActivityLive owns the events. See /styles/activity-photos.
  """
  use Phoenix.Component

  import Web.Components.A, only: [a: 1]
  import Web.Components.Core, only: [button: 1, icon: 1]
  import Web.Components.Messages, only: [confirm_check: 2]

  alias App.Model.ActivityPhoto
  alias Phoenix.LiveView.JS
  alias Service.Format

  @shown 3

  @doc "How many photos the Overview shows. The viewer goes through the rest."
  def shown, do: @shown

  attr :photos, :list, required: true, doc: "the photos the team sees, in order"
  attr :team, :any, required: true
  attr :now, :any, required: true
  attr :images, :map, default: %{}, doc: "images by photo id in place of their files, for /styles"

  @doc """
  The photos in the map's spot: one alone, two side by side, or one large with two
  beside it. Never more than 3. Each opens the viewer.
  """
  def photos(assigns) do
    assigns = assign(assigns, shown: Enum.take(assigns.photos, @shown))

    ~H"""
    <ul id="activity-photos" class={["activity-photos", "is-#{length(@shown)}"]}>
      <li :for={{photo, index} <- Enum.with_index(@shown)} id={"activity-photo-#{photo.id}"}>
        <Web.ActivityPhoto.tile
          id={"activity-photo-#{photo.id}-tile"}
          photo={photo}
          team={@team}
          alt={Web.ActivityPhoto.alt(photo, @team, @now)}
          size={if index == 0, do: :show, else: :tile}
          src={@images[photo.id]}
        />
      </li>
    </ul>
    """
  end

  attr :photos, :list, required: true, doc: "the photos the team sees, in order"
  attr :team, :any, required: true
  attr :activity, :map, required: true
  attr :may_add?, :boolean, default: false

  @doc ~s("All 12 photos", which opens the viewer at the first photo, and Add photos.)
  def links(assigns) do
    ~H"""
    <div
      :if={@photos != [] or @may_add?}
      id="activity-photos-row"
      class="activity-photos-links mb-4"
    >
      <p class="action mb-0">
        <.a
          :if={@photos != []}
          id="activity-photos-all"
          patch={Web.ActivityPhoto.view_path(@team, hd(@photos))}
        >{Format.count(length(@photos), one: "%d photo", many: "All %d photos")}</.a>
      </p>
      <.button
        :if={@may_add?}
        id="activity-photos-add"
        navigate={Web.ActivityPhoto.add_path(@team, @activity.id)}
      >
        Add photos
      </.button>
    </div>
    """
  end

  attr :photos, :list, required: true, doc: "the photos that wait, oldest first"
  attr :ticks, :any, required: true, doc: "the ones checked, by id"
  attr :team, :any, required: true
  attr :now, :any, required: true
  attr :images, :map, default: %{}, doc: "images by photo id in place of their files, for /styles"

  @doc """
  A team admin's Waiting: every photo that waits as a checked tile, with Accept and
  Delete for the checked ones. They start checked, as review lists do. A tile opens
  the viewer, which shows the whole photo before anyone accepts it.
  """
  def waiting(assigns) do
    checked = Enum.count(assigns.photos, &MapSet.member?(assigns.ticks, &1.id))
    assigns = assign(assigns, checked: checked, delete_confirm: delete_confirm(checked))

    ~H"""
    <section id="photos-waiting" class="mb-6">
      <h2 class="subheading">Waiting</h2>
      <p class="hint">Only team admins and the member who added one see it.</p>
      <.form for={%{}} id="photos-waiting-form" phx-change="tick-photos" phx-submit="accept-photos">
        <div class="activity-photo-actions">
          <span id="photos-checked" class="hint">
            {Format.count(@checked, one: "%d checked", many: "%d checked")}
          </span>
          <.button
            id="photos-accept"
            variant={:success}
            disabled={@checked == 0}
            phx-disable-with="Accepting…"
          >
            {if @checked > 0, do: "Accept #{Format.number(@checked)}", else: "Accept"}
          </.button>
          <.button
            id="photos-delete"
            type="button"
            disabled={@checked == 0}
            phx-click="delete-photos"
            phx-disable-with="Deleting…"
            {@delete_confirm}
          >
            Delete
          </.button>
        </div>
        <ul id="photos-waiting-grid" class="activity-photo-grid">
          <li :for={photo <- @photos} id={"photo-#{photo.id}"}>
            <Web.ActivityPhoto.tile
              id={"photo-#{photo.id}-tile"}
              photo={photo}
              team={@team}
              alt={Web.ActivityPhoto.alt(photo, @team, @now)}
              src={@images[photo.id]}
            >
              <input
                type="checkbox"
                id={"photo-#{photo.id}-check"}
                name="photo_ids[]"
                value={photo.id}
                checked={MapSet.member?(@ticks, photo.id)}
              />
            </Web.ActivityPhoto.tile>
            <label for={"photo-#{photo.id}-check"}>
              {Web.ActivityPhoto.added_text(photo, @team, @now)}
            </label>
          </li>
        </ul>
      </.form>
    </section>
    """
  end

  # Delete's confirm (/styles/confirm-dialog#many): a photo has no name, so the count.
  # From 10 it waits on a check box.
  defp delete_confirm(0), do: %{}

  defp delete_confirm(count) do
    one? = count == 1
    photos = Format.count(count, one: "%d photo", many: "%d photos")

    Map.merge(
      %{
        "data-confirm" =>
          "Delete #{photos}? #{if one?, do: "It is", else: "They are"} gone for good.",
        "data-confirm-button" => if(one?, do: "Delete photo", else: "Delete photos"),
        "data-confirm-danger" => true
      },
      confirm_check(count, "I understand #{photos} are gone for good.")
    )
  end

  attr :photos, :list, required: true, doc: "the member's own photos that wait"
  attr :team, :any, required: true
  attr :now, :any, required: true

  @doc """
  A member's own photos that wait, each a small tile with Delete, for one picked by
  mistake. Nobody else on the team sees them until a team admin accepts them.
  """
  def own_waiting(assigns) do
    ~H"""
    <section id="photos-own" class="mb-6">
      <p class="mb-0">
        {Format.count(length(@photos),
          one: "%d of your photos is waiting for a team admin.",
          many: "%d of your photos are waiting for a team admin."
        )}
      </p>
      <p class="hint">
        {if length(@photos) == 1,
          do: "Only you and team admins see it.",
          else: "Only you and team admins see them."}
      </p>
      <ul id="photos-own-grid" class="activity-photo-grid">
        <li :for={photo <- @photos} id={"photo-#{photo.id}"}>
          <Web.ActivityPhoto.tile
            id={"photo-#{photo.id}-tile"}
            photo={photo}
            team={@team}
            alt="Your photo"
          />
          <.a
            id={"photo-#{photo.id}-delete"}
            href="#"
            phx-click="delete-photo"
            phx-value-id={photo.id}
            phx-disable-with="Deleting…"
            {Web.DeleteConfirm.photo()}
          >Delete</.a>
        </li>
      </ul>
    </section>
    """
  end

  attr :photo, ActivityPhoto, required: true, doc: "the photo shown, with who added it"
  attr :list, :list, required: true, doc: "the photos Previous and Next go through"
  attr :team, :any, required: true
  attr :now, :any, required: true
  attr :team_admin?, :boolean, default: false
  attr :may_delete?, :boolean, default: false, doc: "DeleteActivityPhoto.may?/2"
  attr :src, :string, default: nil, doc: "the image in place of the photo's file, for /styles"
  attr :open?, :boolean, default: true, doc: "false on /styles, which shows it in place"

  @doc """
  One photo over the Overview: the photo, then where it is in its list with Previous
  and Next, who added it, whether the team may post it, and its actions. Close, Escape,
  or a click outside goes back to the Overview where it was; the arrow keys and a swipe
  go through the photos (the PhotoViewer hook). A photo that waits goes through the
  waiting ones, and a team admin accepts or deletes it here.
  """
  def viewer(assigns) do
    index = Enum.find_index(assigns.list, &(&1.id == assigns.photo.id)) || 0

    assigns =
      assign(assigns,
        index: index,
        previous: if(index > 0, do: Enum.at(assigns.list, index - 1)),
        next: Enum.at(assigns.list, index + 1),
        waiting?: assigns.photo.status == :waiting
      )

    ~H"""
    <dialog
      id="photo-viewer"
      class="photo-viewer"
      aria-labelledby="photo-viewer-title"
      phx-hook={@open? && "PhotoViewer"}
      phx-mounted={@open? && JS.ignore_attributes(["open"])}
      open={!@open?}
    >
      <div class="photo-viewer-body">
        <div class="photo-viewer-photo">
          <img
            id="photo-viewer-image"
            src={@src || Web.ActivityPhoto.file_path(@team, @photo, :show)}
            alt={Web.ActivityPhoto.alt(@photo, @team, @now)}
            width={@photo.width}
            height={@photo.height}
          />
        </div>
        <div class="photo-viewer-panel">
          <div class="photo-viewer-top">
            <h2 id="photo-viewer-title" class="font-semibold">
              {if @waiting?, do: "Waiting photo", else: "Photo"} {Format.number(@index + 1)} of {Format.number(
                length(@list)
              )}
            </h2>
            <.button
              id="photo-viewer-close"
              size={:sm}
              patch={Web.ActivityPhoto.overview_path(@team, @photo.activity_id)}
              data-viewer="close"
            >
              Close
            </.button>
          </div>
          <div class="photo-viewer-steps">
            <.step id="photo-viewer-previous" to={@previous} team={@team} name="previous">
              <.icon name="chevron-left" size={:sm} /> Previous
            </.step>
            <.step id="photo-viewer-next" to={@next} team={@team} name="next">
              Next <.icon name="chevron-right" size={:sm} />
            </.step>
          </div>
          <dl id="photo-viewer-details">
            <dt>Added by</dt>
            <dd id="photo-viewer-added">{Web.ActivityPhoto.added_on(@photo, @team, @now)}</dd>
            <dt>Posting</dt>
            <dd id="photo-viewer-posting">
              {if @photo.may_post, do: "#{@team.name} may post it.", else: "For the team only."}
            </dd>
            <div :if={@team_admin? or @may_delete?}>
              <dt>Actions</dt>
              <dd>
                <ul id="photo-viewer-actions" class="action-list">
                  <li :if={@team_admin? and @waiting?}>
                    <.a
                      id="photo-viewer-accept"
                      href="#"
                      phx-click="accept-photo"
                      phx-value-id={@photo.id}
                    >Accept photo</.a>
                  </li>
                  <li :if={@team_admin?}>
                    <.a
                      id="photo-viewer-download"
                      href={Web.ActivityPhoto.file_path(@team, @photo, :original)}
                      download={"photo-#{@photo.id}.jpg"}
                    >Download original</.a>
                  </li>
                  <li :if={@team_admin? and !@waiting? and @index > 0}>
                    <.a
                      id="photo-viewer-first"
                      href="#"
                      phx-click="show-photo-first"
                      phx-value-id={@photo.id}
                    >Show first</.a>
                  </li>
                  <li :if={@may_delete?}>
                    <.a
                      id="photo-viewer-delete"
                      href="#"
                      phx-click="delete-photo"
                      phx-value-id={@photo.id}
                      phx-disable-with="Deleting…"
                      {Web.DeleteConfirm.photo()}
                    >Delete photo</.a>
                  </li>
                </ul>
              </dd>
            </div>
          </dl>
        </div>
      </div>
    </dialog>
    """
  end

  attr :id, :string, required: true
  attr :to, :any, required: true, doc: "the photo it goes to, or nil at the list's end"
  attr :team, :any, required: true
  attr :name, :string, required: true
  slot :inner_block, required: true

  # Previous or Next: a link to the photo beside this one, greyed at the list's end.
  defp step(assigns) do
    ~H"""
    <.button
      :if={@to}
      id={@id}
      size={:sm}
      patch={Web.ActivityPhoto.view_path(@team, @to)}
      data-viewer={@name}
    >
      {render_slot(@inner_block)}
    </.button>
    <.button :if={!@to} id={@id} size={:sm} type="button" disabled>
      {render_slot(@inner_block)}
    </.button>
    """
  end
end
