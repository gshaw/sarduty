defmodule Web.ActivityPhotosLive do
  @moduledoc """
  An activity's Photos tab (#1032), on an exercise or an event while the team has
  activity photos (App.Operation.AddActivityPhotos.available?/1). Web.ActivityLive draws
  the page around it, as it does the Members tab; this module owns the tab: the photos
  the viewer sees, and for a team admin the waiting ones checked.

  Everyone on the team sees the accepted photos, the most stars first (#1033), each
  with its star count, the viewer's own marked, who added it and when, and Add photos
  when they may add. A tile opens the photo's page, where everyone stars it. A member
  also sees their own waiting ones, marked Waiting, and never another member's
  (App.Model.ActivityPhoto.visible/2).

  A featured photo says Featured, and a team admin gets Feature or Stop featuring under
  each accepted one: up to 2 show on the activity's Overview.

  A team admin also gets Ask for photos beside Add photos (#1034), which emails everyone
  who attended, and a line under the heading says when the team last asked.

  A team admin gets a Waiting section over them: every waiting photo as a checked tile,
  with Accept and Delete for the checked ones. They start checked, as review lists do,
  and a cleared tile stays cleared. Members send none of its events: the team pages'
  hook drops them, and a team admin viewing as a member is told nothing is saved.
  """
  use Web, {:live_view_app_layout, access: :team}

  alias App.Model.ActivityPhoto
  alias App.Operation.AcceptActivityPhotos
  alias App.Operation.DeleteActivityPhotos
  alias App.Operation.FeatureActivityPhoto
  alias Service.Format
  alias Web.ActivityLive

  def mount(params, session, socket), do: ActivityLive.mount(params, session, socket)

  def handle_params(params, uri, socket) do
    {:noreply, socket} = ActivityLive.handle_params(params, uri, socket)
    {:noreply, socket |> assign(photo_ticks: nil) |> load()}
  end

  # The photos the viewer sees, the most stars first, and the tab's count. Every waiting
  # one starts checked; after an action, only those still checked stay so.
  defp load(socket) do
    %{activity: activity, team_admin?: team_admin?, current_user: user} = socket.assigns
    viewer = %{team_admin?: team_admin?, member: socket.assigns.current_member}

    photos =
      activity
      |> ActivityPhoto.for_activity(viewer)
      |> ActivityPhoto.put_stars(user)
      |> ActivityPhoto.by_stars()

    waiting =
      if team_admin?, do: for(%{status: :waiting} = photo <- photos, do: photo.id), else: []

    ticks =
      case socket.assigns[:photo_ticks] do
        nil -> MapSet.new(waiting)
        kept -> MapSet.intersection(kept, MapSet.new(waiting))
      end

    assign(socket,
      photos: photos,
      photo_ticks: ticks,
      photos_waiting: length(waiting)
    )
  end

  # Feature and Stop featuring, under a tile (#1033). The id comes from the browser:
  # only a photo the tab shows changes.
  def handle_event("feature-photo", %{"id" => id}, socket),
    do: {:noreply, feature(socket, id, true)}

  def handle_event("stop-featuring-photo", %{"id" => id}, socket),
    do: {:noreply, feature(socket, id, false)}

  # The tiles checked, kept so a re-render never checks one again.
  def handle_event("tick-photos", params, socket),
    do: {:noreply, assign(socket, photo_ticks: ticks(socket, params))}

  def handle_event("accept-photos", params, socket) do
    %{current_team: team, activity: activity, current_user: user} = socket.assigns

    case socket |> ticks(params) |> MapSet.to_list() do
      [] ->
        {:noreply, put_flash(socket, :error, "Check the photos to accept first.")}

      ids ->
        {:ok, count} = AcceptActivityPhotos.call(team, activity, ids, user, DateTime.utc_now())

        text = Format.count(count, one: "%d photo accepted.", many: "%d photos accepted.")
        {:noreply, socket |> load() |> put_flash(:info, text)}
    end
  end

  # Delete takes the tiles the page has checked: the button is outside what a form sends.
  def handle_event("delete-photos", _params, socket) do
    %{current_team: team, activity: activity, photo_ticks: ticks} = socket.assigns

    case MapSet.to_list(ticks) do
      [] ->
        {:noreply, put_flash(socket, :error, "Check the photos to delete first.")}

      ids ->
        {:ok, result} = DeleteActivityPhotos.call(team, activity, ids)
        {kind, text} = deleted_text(result)
        {:noreply, socket |> load() |> put_flash(kind, text)}
    end
  end

  def handle_event(event, params, socket), do: ActivityLive.handle_event(event, params, socket)

  defdelegate handle_info(message, socket), to: ActivityLive
  defdelegate render(assigns), to: ActivityLive

  defp feature(socket, id, featured?) do
    with %ActivityPhoto{} = photo <-
           Enum.find(socket.assigns.photos, &(to_string(&1.id) == id)),
         {:ok, _photo} <- FeatureActivityPhoto.call(photo, featured?, DateTime.utc_now()) do
      text = if featured?, do: "Photo featured.", else: "Photo no longer featured."
      socket |> load() |> put_flash(:info, text)
    else
      nil -> socket
      {:error, reason} -> put_flash(socket, :error, FeatureActivityPhoto.error_text(reason))
    end
  end

  defp deleted_text(%{deleted: deleted, kept: 0}),
    do: {:info, Format.count(deleted, one: "%d photo deleted.", many: "%d photos deleted.")}

  # The file store refused some: they stay waiting, to delete again.
  defp deleted_text(%{deleted: deleted, kept: kept}) do
    stayed =
      Format.count(kept,
        one: "%d photo did not delete. Delete it again.",
        many: "%d photos did not delete. Delete them again."
      )

    went = Format.count(deleted, one: "%d photo deleted.", many: "%d photos deleted.")
    {:error, if(deleted > 0, do: "#{went} #{stayed}", else: stayed)}
  end

  # Ids come from the browser; only waiting photos the tab shows stay checked.
  defp ticks(socket, params) do
    waiting =
      for %{status: :waiting} = photo <- socket.assigns.photos, into: MapSet.new(), do: photo.id

    params
    |> Map.get("photo_ids", [])
    |> Enum.flat_map(fn id ->
      case Integer.parse(id) do
        {id, ""} -> [id]
        _other -> []
      end
    end)
    |> MapSet.new()
    |> MapSet.intersection(waiting)
  end

  attr :activity, :map, required: true
  attr :team, :any, required: true
  attr :photos, :list, required: true, doc: "the photos the viewer sees, newest first"
  attr :ticks, :any, required: true, doc: "the waiting photos checked, by id"
  attr :team_admin?, :boolean, default: false
  attr :may_add?, :boolean, default: false, doc: "whether the viewer may add photos now"
  attr :may_ask?, :boolean, default: false, doc: "whether the viewer asks for photos (#1034)"

  attr :ask, :any,
    default: nil,
    doc: "the team's last ask, AskForActivityPhotos.last_ask/1's, for a team admin"

  attr :now, :any, required: true

  @doc """
  The tab, drawn by Web.ActivityLive's page. A team admin's waiting photos are the
  checked tiles under Waiting; everything else the viewer sees is in the grid under the
  count, a member's own waiting ones with their badge.
  """
  def photos_tab(assigns) do
    waiting =
      if assigns.team_admin?, do: Enum.filter(assigns.photos, &(&1.status == :waiting)), else: []

    checked = Enum.count(waiting, &MapSet.member?(assigns.ticks, &1.id))

    assigns =
      assign(assigns,
        waiting: waiting,
        shown: assigns.photos -- waiting,
        checked: checked,
        delete_confirm: delete_confirm(checked)
      )

    ~H"""
    <section id="activity-photos">
      <section :if={@waiting != []} id="photos-waiting" class="mb-8">
        <h2 class="subheading">Waiting</h2>
        <p class="hint">Only team admins and the member who added one see it.</p>
        <.form
          for={%{}}
          id="photos-waiting-form"
          phx-change="tick-photos"
          phx-submit="accept-photos"
        >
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
              {if @checked > 0, do: "Accept #{@checked}", else: "Accept"}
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
            <li :for={photo <- @waiting} id={"photo-#{photo.id}"}>
              <Web.ActivityPhoto.tile
                id={"photo-#{photo.id}-tile"}
                photo={photo}
                team={@team}
                alt={alt(photo, @team, @now)}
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

      <.heading_row :if={@shown != []} id="photos-heading">
        <h2 id="photos-count" class="subheading">
          {Format.count(length(@shown), one: "%d photo", many: "%d photos")}
        </h2>
        <:action :if={@may_ask? or @may_add?}>
          <.ask_button :if={@may_ask?} team={@team} activity={@activity} />
          <.button
            :if={@may_add?}
            id="photos-add"
            navigate={Web.ActivityPhoto.add_path(@team, @activity.id)}
          >
            Add photos
          </.button>
        </:action>
      </.heading_row>
      <.asked :if={@shown != []} ask={@ask} team={@team} />
      <ul :if={@shown != []} id="photos-grid" class="activity-photo-grid">
        <li :for={photo <- @shown} id={"photo-#{photo.id}"}>
          <Web.ActivityPhoto.tile
            id={"photo-#{photo.id}-tile"}
            photo={photo}
            team={@team}
            alt={alt(photo, @team, @now)}
            stars
          />
          <span class="block">{Web.ActivityPhoto.added_text(photo, @team, @now)}</span>
          <.badge :if={photo.status == :waiting} id={"photo-#{photo.id}-waiting"}>Waiting</.badge>
          <.badge :if={photo.featured_at} id={"photo-#{photo.id}-featured"}>Featured</.badge>
          <%!-- A team admin features up to 2 on the Overview (#1033). --%>
          <.a
            :if={@team_admin? and photo.status == :accepted and !photo.featured_at}
            id={"photo-#{photo.id}-feature"}
            class="block"
            href="#"
            phx-click="feature-photo"
            phx-value-id={photo.id}
          >Feature</.a>
          <.a
            :if={@team_admin? and photo.featured_at}
            id={"photo-#{photo.id}-stop-featuring"}
            class="block"
            href="#"
            phx-click="stop-featuring-photo"
            phx-value-id={photo.id}
          >Stop featuring</.a>
        </li>
      </ul>

      <div :if={@shown == []} id="photos-empty">
        <p class="hint">
          {if @may_add?, do: "No photos yet. Add the first.", else: "No photos yet."}
        </p>
        <.asked ask={@ask} team={@team} />
        <div :if={@may_ask? or @may_add?} class="flex flex-wrap gap-2">
          <.ask_button :if={@may_ask?} team={@team} activity={@activity} />
          <.button
            :if={@may_add?}
            id="photos-add"
            navigate={Web.ActivityPhoto.add_path(@team, @activity.id)}
          >
            Add photos
          </.button>
        </div>
      </div>
    </section>
    """
  end

  attr :team, :any, required: true
  attr :activity, :map, required: true

  # Ask for photos (#1034), beside Add photos, for a team admin.
  defp ask_button(assigns) do
    ~H"""
    <.button id="photos-ask" navigate={Web.ActivityPhotoAskLive.path(@team, @activity.id)}>
      Ask for photos
    </.button>
    """
  end

  attr :ask, :any, required: true
  attr :team, :any, required: true

  # When the team last asked, and how many members: "Asked 10 members on Nov 9, 2026."
  defp asked(assigns) do
    ~H"""
    <p :if={@ask} id="photos-asked" class="hint mb-4">
      Asked {Format.count(@ask.count, one: "%d member", many: "%d members")} on {Format.date_short(
        @ask.asked_at,
        @team.timezone
      )}.
    </p>
    """
  end

  # What the photo shows, for someone who cannot see it: its caption, or who it is from.
  defp alt(%ActivityPhoto{caption: caption}, _team, _now) when is_binary(caption), do: caption

  defp alt(photo, team, now) do
    case Web.ActivityPhoto.added_by(photo, team, now) do
      nil -> "Photo"
      name -> "Photo from #{name}"
    end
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
end
