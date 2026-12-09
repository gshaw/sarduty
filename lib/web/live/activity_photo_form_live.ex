defmodule Web.ActivityPhotoFormLive do
  use Web,
      {:live_view_app_layout,
       access: :team, view_events: ["validate", "remove"], member_events: ["save"]}

  alias App.Operation.AddActivityPhotos
  alias Service.Format
  alias Web.ActivityLive
  alias Web.Components.Reply

  # Add photos, /teams/:subdomain/activities/:id/photos/new (#1032): someone who was at
  # an activity adds their photos of it. It opens only for whoever may add now
  # (AddActivityPhotos.may_add?/4): a member who attended, or a team admin. Anyone else
  # gets a 404. It is the one page activity photos have: Add photos and Cancel go back
  # to the activity's Overview.
  #
  # Change photo's layout: the photos on the left and the rules in a panel beside them.
  # On a phone the rules come first. A computer gets a box that takes photos dropped on
  # it, and a phone Take a photo, which opens its camera, and Select photos. Each photo
  # uploads the moment it is picked and is checked on arrival
  # (Service.ActivityPhoto.check/1), so one SAR Duty cannot read is refused at once, by
  # name. No tools here: adding 20 stays quick.
  #
  # The send needs one box checked: the team may post the photos. A photo the team
  # cannot post has no place here, so no photo carries a flag. Add reads each photo,
  # which can take a while for 20, so it runs beside the page (start_async,
  # docs/jobs.md) and the page says Adding… until it lands on the Overview. A team
  # admin's photos are the team's at once; a member's wait for a team admin.
  @rules [
    "No one the team came to help, and no one from the public, unless they said yes.",
    "No licence plates, house numbers, or maps of a search.",
    "Ask a member before you add a close-up of them."
  ]

  def mount(%{"id" => id}, _session, socket) do
    %{current_team: team, team_admin?: team_admin?, current_user: user} = socket.assigns
    activity = ActivityLive.fetch_activity(team, id)
    now = DateTime.utc_now()
    # Who adds: the member logged in, or a team admin's own member row when they have one.
    who = %{user: user, team_admin?: team_admin?, member: Reply.replier(socket.assigns, now)}
    if !AddActivityPhotos.may_add?(team, activity, who, now), do: raise(Web.Status.NotFound)

    socket =
      socket
      |> assign(
        page_title: "#{activity.title} · Add photos",
        team: team,
        activity: activity,
        who: who,
        may_post?: false,
        error: nil,
        adding: nil
      )
      |> allow_upload(:photos,
        # A browser that does not know HEIC sends it with no type: its name lets it in.
        accept: ~w(image/* .heic .heif),
        max_entries: Service.ActivityPhoto.max_photos(),
        max_file_size: Service.ActivityPhoto.max_bytes(),
        auto_upload: true,
        progress: &handle_progress/3
      )

    {:ok, socket}
  end

  defp handle_progress(:photos, %{done?: true} = entry, socket) do
    checked =
      consume_uploaded_entry(socket, entry, fn %{path: path} ->
        {:postpone, path |> File.read!() |> Service.ActivityPhoto.check()}
      end)

    case checked do
      :ok ->
        {:noreply, socket}

      {:error, text} ->
        {:noreply,
         socket
         |> cancel_upload(:photos, entry.ref)
         |> put_flash(:error, "#{entry.client_name}: #{text}")}
    end
  end

  defp handle_progress(:photos, _entry, socket), do: {:noreply, socket}

  def handle_event("validate", params, socket),
    do: {:noreply, socket |> assign_send(params) |> refuse_uploads()}

  def handle_event("remove", %{"ref" => ref}, socket) do
    known? = Enum.any?(socket.assigns.uploads.photos.entries, &(&1.ref == ref))
    {:noreply, if(known?, do: cancel_upload(socket, :photos, ref), else: socket)}
  end

  def handle_event("save", _params, %{assigns: %{adding: count}} = socket) when is_integer(count),
    do: {:noreply, socket}

  def handle_event("save", params, socket) do
    socket = socket |> assign_send(params) |> refuse_uploads()
    entries = socket.assigns.uploads.photos.entries

    cond do
      entries == [] ->
        {:noreply, assign(socket, error: :none)}

      not socket.assigns.may_post? ->
        {:noreply, assign(socket, error: :may_post)}

      # One still on its way, or one removed that has yet to leave the upload.
      Enum.any?(entries, &(!&1.done? or &1.cancelled?)) ->
        {:noreply,
         put_flash(socket, :error, "The photos are still uploading. Add them once they finish.")}

      true ->
        {:noreply, add(socket)}
    end
  end

  # The permission box, kept so a re-render never clears it. A change to the form clears
  # the last Add's error: it shows again if Add still finds it.
  defp assign_send(socket, params),
    do: assign(socket, may_post?: params["may_post"] == "true", error: nil)

  # The uploads move to a folder of this send's own, and the photos are read beside the
  # page. The folder goes when the reading ends, whatever it did.
  defp add(socket) do
    %{team: team, activity: activity, who: who, may_post?: may_post?} = socket.assigns
    dir = Path.join(System.tmp_dir!(), "sarduty-add-photos-#{Ecto.UUID.generate()}")
    File.mkdir_p!(dir)

    paths =
      consume_uploaded_entries(socket, :photos, fn %{path: path}, entry ->
        kept = Path.join(dir, entry.uuid)
        # The same disk moves it; another disk copies it.
        with {:error, _reason} <- File.rename(path, kept), do: File.cp!(path, kept)
        {:ok, kept}
      end)

    socket
    |> assign(adding: length(paths))
    |> start_async(:add, fn ->
      try do
        AddActivityPhotos.call(team, activity, who, paths, may_post?, DateTime.utc_now())
      after
        File.rm_rf(dir)
      end
    end)
  end

  def handle_async(:add, {:ok, {:ok, %{added: added} = result}}, socket) when added > 0 do
    %{team: team, activity: activity} = socket.assigns
    {kind, text} = AddActivityPhotos.result_text(result)

    {:noreply,
     socket
     |> put_flash(kind, text)
     |> push_navigate(to: Web.ActivityPhoto.overview_path(team, activity.id))}
  end

  def handle_async(:add, {:ok, {:ok, result}}, socket) do
    {kind, text} = AddActivityPhotos.result_text(result)
    {:noreply, socket |> assign(adding: nil) |> put_flash(kind, text)}
  end

  def handle_async(:add, {:ok, {:error, reason}}, socket) do
    {:noreply,
     socket |> assign(adding: nil) |> put_flash(:error, AddActivityPhotos.error_text(reason))}
  end

  def handle_async(:add, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> assign(adding: nil)
     |> put_flash(:error, "The photos did not save. Add them again.")}
  end

  # A file the upload will not take, such as one over 25 MB, goes, and so does every
  # photo past the 20th, so what is listed is what Add sends.
  defp refuse_uploads(socket) do
    upload = socket.assigns.uploads.photos

    socket = upload |> invalid() |> Enum.reduce(socket, &refuse(&2, upload, &1))
    over = socket.assigns.uploads.photos |> picked() |> Enum.drop(upload.max_entries)

    if over == [] do
      socket
    else
      over
      |> Enum.reduce(socket, &cancel_upload(&2, :photos, &1.ref))
      |> put_flash(:error, "#{AddActivityPhotos.error_text(:too_many)} The rest were left out.")
    end
  end

  defp invalid(upload), do: Enum.reject(upload.entries, & &1.valid?)

  # The photos still picked: one that was removed stays with the upload for a moment.
  defp picked(upload), do: Enum.reject(upload.entries, & &1.cancelled?)

  defp refuse(socket, upload, entry) do
    error = upload |> upload_errors(entry) |> List.first()

    socket
    |> cancel_upload(:photos, entry.ref)
    |> put_flash(:error, "#{entry.client_name}: #{upload_error(error, upload, "photos")}")
  end

  def render(assigns) do
    assigns =
      assign(assigns,
        rules: @rules,
        entries: picked(assigns.uploads.photos),
        back: Web.ActivityPhoto.overview_path(assigns.team, assigns.activity.id)
      )

    ~H"""
    <.breadcrumbs>
      <:item label="Activities" path={~p"/teams/#{@team}/activities"} />
      <:item label={@activity.ref_id} path={@back} />
      <:item label="Add photos" />
    </.breadcrumbs>
    <h1 class="title">Add photos</h1>
    <p id="photos-lead" class="lead">
      From {@activity.title}, {Format.date_short(@activity.started_at, @team.timezone)}. {lead(@who)}
    </p>

    <form id="photos-form" phx-change="validate" phx-submit="save">
      <div class="cert-layout">
        <div class="cert-layout-file">
          <div
            id="photos-pick"
            phx-hook="PhotoPick"
            phx-drop-target={@adding == nil && @uploads.photos.ref}
            class={["mb-6", @error == :none && "field-error"]}
          >
            <span id="photos-label" class="label block mb-1">Photos</span>
            <.error :if={@error == :none} id="photos-error">
              {AddActivityPhotos.error_text(:none)}
            </.error>
            <div id="photos-drop" class="photo-drop is-many">
              <div class="photo-drop-body">
                <span class="photo-drop-text">Drop photos here.</span>
                <div class="flex flex-wrap gap-2">
                  <%!-- The camera on the back of the phone: the photo is of the activity. --%>
                  <.button
                    id="photos-take"
                    type="button"
                    class="activity-photo-take"
                    disabled={@adding != nil}
                    data-photo-pick="camera"
                    data-photo-capture="environment"
                  >
                    Take a photo
                  </.button>
                  <.button
                    id="photos-select"
                    type="button"
                    disabled={@adding != nil}
                    data-photo-pick="file"
                  >
                    Select photos
                  </.button>
                </div>
              </div>
            </div>
            <p class="hint mt-2">
              Up to {Service.ActivityPhoto.max_photos()} at a time, {Format.file_size(
                Service.ActivityPhoto.max_bytes()
              )} each.
            </p>
            <%!-- Both buttons open this one input: Take a photo with the camera asked for. --%>
            <.live_file_input upload={@uploads.photos} class="hidden" aria-labelledby="photos-label" />

            <ul
              :if={@entries != []}
              id="photos-picked"
              class="activity-photo-files"
            >
              <li :for={entry <- @entries} id={"photos-entry-#{entry.ref}"}>
                <%!-- A phone's own preview. A browser that cannot draw the file leaves the thumb plain. --%>
                <span class="activity-photo-thumb">
                  <.live_img_preview entry={entry} alt="" data-hide-on-error />
                </span>
                <strong class="block">{entry.client_name}</strong>
                <span class="hint block">
                  {Format.file_size(entry.client_size)}{if !entry.done?,
                    do: " · Uploading"}
                </span>
                <.a
                  id={"photos-remove-#{entry.ref}"}
                  href="#"
                  phx-click="remove"
                  phx-value-ref={entry.ref}
                >Remove</.a>
              </li>
            </ul>
            <.spinner :if={@adding} id="photos-adding" class="block mt-4">
              {Format.count(@adding, one: "Adding %d photo…", many: "Adding %d photos…")}
            </.spinner>
          </div>

          <.input
            type="checkbox"
            id="photos-may-post"
            name="may_post"
            label={"#{@team.name} may post these on its website and social media."}
            checked={@may_post?}
            errors={if @error == :may_post, do: [AddActivityPhotos.error_text(:may_post)], else: []}
          >
            Adding photos needs this. Leave out one the team cannot post. Ask a team admin to
            take one down at any time.
          </.input>

          <.form_actions class="mt-6">
            <.button
              id="photos-save"
              variant={:success}
              disabled={@adding != nil}
              phx-disable-with="Adding…"
            >
              {save_text(@adding, length(@entries))}
            </.button>
            <.button id="photos-cancel" navigate={@back}>Cancel</.button>
          </.form_actions>
        </div>
        <aside class="cert-layout-panel photo-guide-first">
          <h2 class="subheading">Before you add</h2>
          <ul id="photos-rules" class="activity-photo-rules">
            <li :for={rule <- @rules}>{rule}</li>
          </ul>
        </aside>
      </div>
    </form>
    """
  end

  # A team admin's photos skip the wait: they are who would accept them.
  defp lead(%{team_admin?: true}), do: "The team sees them as soon as you add them."
  defp lead(_member), do: "A team admin looks at them before the team sees them."

  defp save_text(adding, _picked) when is_integer(adding), do: "Adding…"
  defp save_text(nil, 0), do: "Add photos"

  defp save_text(nil, picked),
    do: Format.count(picked, one: "Add %d photo", many: "Add %d photos")
end
