defmodule Web.MemberPhotoFormLive do
  use Web, :live_view_app_layout

  alias App.Model.Member
  alias App.Model.MemberPhoto
  alias App.Model.PhotoAsk
  alias App.Model.Team
  alias App.Operation.AcceptMemberPhoto
  alias App.Operation.AddOwnPhoto
  alias App.Operation.CheckMemberPhoto
  alias App.Operation.CleanUpPhoto
  alias App.Operation.LoadImage
  alias App.Operation.SetMemberPhoto
  alias Web.Navigation
  alias Web.PhotoAskLinks

  # Change photo (#1028): someone takes or selects a photo, places the face in the oval,
  # and saves it. One page before and after a photo is in: the photo on the left, in the
  # square the box was, with its tools under it, and a panel on the right, as Check a
  # certificate has. Before, the panel holds the photo on the card now and the guide;
  # after, the square as the card will show it, and Save photo.
  #
  # Three routes open it, each through a module that says who (Web.RouterTest keys access
  # on the module), or, for the email's link, this one:
  #
  # - A team admin changes any member's, at /teams/:subdomain/members/:id/photo
  #   (Web.MemberPhotoLive), on every team, Member photos on or not, and it is the
  #   member's photo at once. Remove photo is theirs too. Saving or Cancel goes back
  #   where they came from: `?from=card` (the ID card tab), or the member's page.
  #   `?waiting=1` opens the photo the member added that waits (#1029), where they placed
  #   it, so a team admin fixes the framing rather than declining for it. There is
  #   nothing to pick, and saving accepts it (AcceptMemberPhoto).
  # - A member changes their own, at /teams/:subdomain/me/photo (Web.MePhotoLive), with
  #   Member photos on. Theirs waits for a team admin (AddOwnPhoto), and a decline of
  #   their last one shows above the guide. A team admin's own waits for nobody.
  # - The email that asks a member for a photo (#1030) opens it at /photos/:token, with
  #   no login, on the narrow layout: one column, the guide first. The token names the
  #   ask, and so the member. Nothing the session or the form says changes who. Their
  #   photo waits too, and adding it closes the ask, so the link works once. One too old,
  #   or whose ask closed, says so.
  #
  # The photo uploads the moment it is picked, dropped, or pasted, and another replaces
  # it the same way. Service.MemberPhoto reads it, HEIC too, into a JPEG the page shows for
  # placing, since a browser cannot show every photo a phone takes. That copy lives in
  # this page's memory until it saves. The PhotoPlace hook (assets/js/photo_place.js)
  # moves it, fills in where it was placed, and moves the panel's preview with it.
  #
  # While Clean up is available (#1031, App.Operation.CleanUpPhoto) it runs by itself on
  # the photo picked, and the page says so while it waits. The cleaned-up photo is
  # finished (#1181): the square shows it as it is, with no oval and nothing to move,
  # over a Clean up switch that is on. Off shows the photo as taken, to place by hand.
  # The page keeps both, and saves the one the switch shows. SAR Duty warns about
  # what it can tell for sure, and never blocks: with a warning, picking another leads.
  # When Clean up does not answer, a toast says so and the photo is placed as taken.
  # With Clean up off, nothing here mentions it.
  @rules [
    "Head and shoulders, facing the camera",
    "A plain, light wall behind you",
    "Daylight or a bright room",
    "No hat or sunglasses. Glasses are fine."
  ]

  # The rules while Clean up is available: the wall no longer matters.
  @clean_up_rules [
    "Head and shoulders, facing the camera",
    "Daylight or a bright room",
    "No hat or sunglasses. Glasses are fine.",
    "Any background. SAR Duty removes it."
  ]

  # The drawn examples in priv/static/images, so the guide shows nobody real. Busy
  # background goes while Clean up is available.
  @busy_background {"photo-guide-busy-background.svg", "Busy background"}
  @bad [
    {"photo-guide-sunglasses.svg", "Sunglasses"},
    {"photo-guide-hat.svg", "Hat or helmet"},
    {"photo-guide-dark.svg", "Too dark"},
    {"photo-guide-someone-else.svg", "Someone else in it"},
    @busy_background
  ]

  # Each route's module says whose page this is, never the params: a query string can
  # add an `id` to any URL.
  def mount(%{"token" => token}, _session, socket) do
    socket =
      case PhotoAskLinks.find_ask(token) do
        {:ok, ask} ->
          socket |> assign(token: token) |> assign_asked(ask) |> assign_page()

        :ended ->
          assign(socket, page_title: "This link no longer works", ended?: true)

        :error ->
          raise Web.Status.NotFound
      end

    {:ok, socket, layout: {Web.Layouts, :narrow}}
  end

  @doc "Web.MemberPhotoLive's mount: a team admin's Change photo, on every team."
  def mount_for_team_admin(%{"id" => id} = params, socket) do
    team = socket.assigns.current_team
    member = team |> Member.find!(id) |> Map.put(:team, team) |> CheckMemberPhoto.call()

    socket
    |> assign(team: team, token: nil, own?: false, waits?: false, member: member, declined: nil)
    |> assign(back: back(team, member, params["from"]))
    |> assign_page()
    |> assign_waiting(params["waiting"])
    |> then(&{:ok, &1})
  end

  @doc """
  Web.MePhotoLive's mount: the photo of the member logged in. A team admin who is also a
  member checks photos, so their own waits for nobody.
  """
  def mount_own(socket) do
    %{current_team: team, current_member: member, team_admin?: team_admin?} = socket.assigns
    if !Team.member_photos?(team), do: raise(Web.Status.NotFound)

    socket
    |> assign(team: team, token: nil, own?: true, waits?: !team_admin?, member: member)
    |> assign(declined: MemberPhoto.declined_for_member(member), back: ~p"/teams/#{team}/me")
    |> assign_page()
    |> then(&{:ok, &1})
  end

  defp assign_page(socket) do
    socket
    |> assign(page_title: title(socket.assigns), photo: nil, photo_count: 0, waiting: nil)
    |> assign(ended?: false, done?: false)
    |> assign(clean_up_available?: CleanUpPhoto.available?())
    |> assign_no_clean_up()
    |> allow_upload(:file,
      accept: ~w(image/*),
      max_entries: 1,
      max_file_size: Service.MemberPhoto.max_bytes(),
      auto_upload: true,
      progress: &handle_progress/3
    )
  end

  defp title(%{token: token}) when is_binary(token), do: "Add a photo"

  defp title(%{own?: true, member: member}),
    do: if(member.has_photo, do: "Change your photo", else: "Add a photo")

  defp title(%{member: member}), do: "Change #{member.name}'s photo"

  # The photo the member added that waits (#1029), in the square where they placed it,
  # with the cleaned-up one beside it while Clean up is available. The photo as taken
  # starts where the member left it, or in the middle when they sent the cleaned-up one.
  defp assign_waiting(socket, nil), do: socket

  defp assign_waiting(socket, _waiting) do
    with %MemberPhoto{} = waiting <- MemberPhoto.waiting_for_member(socket.assigns.member),
         {:read, taken} when is_binary(taken) <- {:read, AddOwnPhoto.bytes(waiting, :taken)} do
      assign_waiting(socket, waiting, taken)
    else
      {:read, nil} -> back_with_error(socket, AcceptMemberPhoto.not_read())
      nil -> back_with_error(socket, no_longer_waiting())
    end
  end

  defp assign_waiting(socket, waiting, taken) do
    %{member: member, clean_up_available?: available?} = socket.assigns
    cleaned = if available?, do: waiting_side(waiting, :cleaned)

    socket
    |> assign(page_title: "#{member.name}'s new photo", waiting: waiting, photo_count: 1)
    |> assign(photo: waiting_side(waiting, :taken, taken), cleaned: cleaned)
    |> assign(clean_up?: cleaned != nil and waiting.clean_up)
  end

  defp back_with_error(socket, text),
    do: socket |> put_flash(:error, text) |> push_navigate(to: socket.assigns.back)

  defp waiting_side(waiting, :cleaned) do
    with true <- MemberPhoto.cleaned?(waiting),
         bytes when is_binary(bytes) <- AddOwnPhoto.bytes(waiting, :cleaned) do
      waiting_side(waiting, :cleaned, bytes)
    else
      _none -> nil
    end
  end

  defp waiting_side(waiting, shape, bytes) do
    {width, height} = MemberPhoto.size(waiting, shape)

    placed =
      if shape == MemberPhoto.shape(waiting),
        do: MemberPhoto.placed(waiting),
        else: Service.MemberPhoto.middle()

    showable(%{bytes: bytes, width: width, height: height}, placed)
  end

  defp no_longer_waiting,
    do:
      "This photo is no longer waiting. Another team admin decided it, or the member added another."

  defp not_kept, do: "SAR Duty could not keep the photo. Try again."

  # Nothing cleaned up: before a photo is picked, with Clean up off, or when it did not
  # answer. `cleaned` is the cleaned-up photo, `clean_up?` the switch, and `warnings`
  # what CleanUpPhoto found.
  defp assign_no_clean_up(socket),
    do: assign(socket, cleaning?: false, cleaned: nil, clean_up?: false, warnings: [])

  # The member the ask names, adding their own. Logged in to the ask's team, the bar
  # names it, as the reply links do.
  defp assign_asked(socket, %PhotoAsk{team: team, member: member}) do
    socket =
      if Navigation.opens_team?(socket.assigns, team),
        do: assign(socket, current_team: team),
        else: socket

    assign(socket,
      team: team,
      own?: true,
      waits?: true,
      member: member,
      declined: MemberPhoto.declined_for_member(member),
      back: nil
    )
  end

  defp back(team, member, "card"), do: ~p"/teams/#{team}/members/#{member.id}/card"
  defp back(team, member, _from), do: ~p"/teams/#{team}/members/#{member.id}"

  defp handle_progress(:file, %{done?: true} = entry, socket) do
    bytes = consume_uploaded_entry(socket, entry, fn %{path: path} -> {:ok, File.read!(path)} end)

    {:noreply, pick(socket, bytes)}
  end

  defp handle_progress(:file, _entry, socket), do: {:noreply, socket}

  defp pick(socket, bytes) do
    case Service.MemberPhoto.prepare(bytes) do
      {:ok, photo} ->
        socket
        |> cancel_async(:clean_up)
        |> assign_no_clean_up()
        |> assign(photo: showable(photo))
        |> update(:photo_count, &(&1 + 1))
        |> clean_up(photo)

      {:error, text} ->
        put_flash(socket, :error, text)
    end
  end

  defp showable(photo, placed \\ Service.MemberPhoto.middle()) do
    Map.merge(photo, %{
      src: "data:image/jpeg;base64," <> Base.encode64(photo.bytes),
      placed: placed
    })
  end

  # Clean up runs by itself, apart from the page, which says so while it waits.
  defp clean_up(%{assigns: %{clean_up_available?: true}} = socket, photo) do
    socket
    |> assign(cleaning?: true)
    |> start_async(:clean_up, fn -> CleanUpPhoto.call(photo, :member) end)
  end

  defp clean_up(socket, _photo), do: socket

  def handle_async(:clean_up, {:ok, {:ok, result}}, %{assigns: %{cleaning?: true}} = socket) do
    {:noreply,
     assign(socket,
       cleaning?: false,
       cleaned: showable(result.cleaned),
       clean_up?: true,
       warnings: result.warnings
     )}
  end

  # It did not answer: the photo is placed as taken, as with Clean up off.
  def handle_async(:clean_up, _no_answer, %{assigns: %{cleaning?: true}} = socket) do
    place =
      if socket.assigns.own?, do: "Place your photo yourself.", else: "Place the photo yourself."

    {:noreply,
     socket |> assign_no_clean_up() |> put_flash(:error, "Clean up did not answer. #{place}")}
  end

  def handle_async(:clean_up, _late, socket), do: {:noreply, socket}

  def handle_event("validate", _params, socket), do: {:noreply, refuse_upload(socket)}

  def handle_event("camera-failed", _params, socket),
    do: {:noreply, put_flash(socket, :error, "The camera did not start. Select a photo instead.")}

  # The Clean up switch: which of the two photos the square shows.
  def handle_event("clean-up", _params, socket),
    do: {:noreply, update(socket, :clean_up?, &(!&1 and socket.assigns.cleaned != nil))}

  def handle_event("save", params, socket) do
    %{member: member, photo: photo} = socket.assigns

    if photo do
      placement = Service.MemberPhoto.placement(params["photo"] || %{})
      placed = socket.assigns |> shape() |> Service.MemberPhoto.placed_on(placement)
      {:noreply, save(socket, member, photo, placed)}
    else
      {:noreply, put_flash(socket, :error, "Take a photo, or select one.")}
    end
  end

  def handle_event("clean-up-photo", _params, %{assigns: %{own?: false}} = socket) do
    case LoadImage.original_photo(socket.assigns.member) do
      {:ok, bytes, _content_type} ->
        {:noreply, pick(socket, bytes)}

      :error ->
        {:noreply, put_flash(socket, :error, "SAR Duty could not read the photo. Try again.")}
    end
  end

  # A team admin's, on a member with a photo. Its ID card shows a placeholder after.
  def handle_event(
        "remove-photo",
        _params,
        %{assigns: %{own?: false, member: %Member{}}} = socket
      ) do
    %{team: team, current_user: user, member: member, back: back} = socket.assigns

    case SetMemberPhoto.call(team, member, nil, user, DateTime.utc_now()) do
      :ok ->
        {:noreply,
         socket |> put_flash(:info, "#{member.name}: Photo removed.") |> push_navigate(to: back)}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}
    end
  end

  # From the ask's link: the ask is read again, since it may have closed while the page
  # was open. The photo waits, and the page says so, with nowhere to go without a login.
  defp save(%{assigns: %{token: token}} = socket, _member, photo, placed) when is_binary(token) do
    with {:ok, ask} <- PhotoAskLinks.find_ask(token),
         {:ok, _waiting} <-
           AddOwnPhoto.call(ask.member, photo, placed, kept_clean_up(socket), ask) do
      socket
      |> assign(page_title: "Photo added", done?: true, photo: nil)
      |> assign_no_clean_up()
    else
      {:error, :not_kept} ->
        put_flash(socket, :error, not_kept())

      _ended ->
        socket
        |> assign(page_title: "This link no longer works", ended?: true, photo: nil)
        |> assign_no_clean_up()
    end
  end

  # A member's own photo waits for a team admin.
  defp save(%{assigns: %{waits?: true, back: back}} = socket, member, photo, placed) do
    case AddOwnPhoto.call(member, photo, placed, kept_clean_up(socket)) do
      {:ok, _waiting} ->
        socket
        |> put_flash(:info, "Photo added. A team admin checks it.")
        |> push_navigate(to: back)

      {:error, :not_kept} ->
        put_flash(socket, :error, not_kept())
    end
  end

  # The photo the member added, as the team admin placed it now (#1029): accepted. A
  # refusal from the team's records leaves it waiting, where it is placed.
  defp save(%{assigns: %{waiting: %MemberPhoto{} = waiting}} = socket, _member, _photo, placed) do
    %{team: team, current_user: user, clean_up?: clean_up?, back: back} = socket.assigns

    case AcceptMemberPhoto.call(team, waiting, placed, clean_up?, user, DateTime.utc_now()) do
      {:ok, _accepted} ->
        socket |> put_flash(:info, "Photo accepted.") |> push_navigate(to: back)

      {:error, :decided} ->
        back_with_error(socket, no_longer_waiting())

      {:error, text} when is_binary(text) ->
        put_flash(socket, :error, text)

      {:error, _reason} ->
        put_flash(socket, :error, "SAR Duty cannot read this photo. Decline it instead.")
    end
  end

  # A team admin's goes as the switch shows it: nothing waits, so nothing else is kept.
  # Back where they came from.
  defp save(socket, member, _photo, {turns, square}) do
    %{team: team, current_user: user, own?: own?, back: back} = socket.assigns

    with {:ok, jpeg} <- Service.MemberPhoto.place(shown(socket.assigns).bytes, turns, square),
         :ok <- SetMemberPhoto.call(team, member, jpeg, user, DateTime.utc_now()) do
      socket
      |> put_flash(:info, if(own?, do: "Photo saved.", else: "#{member.name}: Photo saved."))
      |> push_navigate(to: back)
    else
      {:error, text} when is_binary(text) ->
        put_flash(socket, :error, text)

      {:error, _reason} ->
        put_flash(socket, :error, "SAR Duty cannot read this photo. Select another.")
    end
  end

  defp shown(%{cleaned: %{} = cleaned, clean_up?: true}), do: cleaned
  defp shown(%{photo: photo}), do: photo

  defp shape(%{cleaned: %{}, clean_up?: true}), do: :cleaned
  defp shape(_assigns), do: :taken

  # What a waiting photo keeps of Clean up, as AddOwnPhoto takes it: the cleaned-up
  # photo and where the switch is. Nil with Clean up off, or when it did not answer.
  defp kept_clean_up(%{assigns: %{cleaned: nil}}), do: nil
  defp kept_clean_up(%{assigns: %{cleaned: cleaned, clean_up?: on?}}), do: {cleaned, on?}

  # A file the upload will not take, such as one over 10 MB: say so and drop it, so the
  # buttons are ready for another.
  defp refuse_upload(socket) do
    upload = socket.assigns.uploads.file

    case Enum.find(upload.entries, &(!&1.valid?)) do
      nil ->
        socket

      entry ->
        error = upload |> upload_errors(entry) |> List.first()

        socket
        |> cancel_upload(:file, entry.ref)
        |> put_flash(:error, upload_error(error, upload, "a photo"))
    end
  end

  def render(%{ended?: true} = assigns) do
    ~H"""
    <h1 class="title">This link no longer works</h1>
    <p id="photo-link-ended">Ask a team admin for a new one.</p>
    """
  end

  def render(%{done?: true} = assigns) do
    ~H"""
    <h1 class="title">Photo added</h1>
    <p id="photo-link-done">{save_hint(true, @member, @team)}</p>
    """
  end

  # The ask's link, on the narrow layout: one column, the guide before the buttons.
  def render(%{token: token} = assigns) when is_binary(token) do
    assigns = assign_shown(assigns)

    ~H"""
    <p id="photo-team" class="hint mb-1">{@team.name}</p>
    <h1 class="title">{@page_title}</h1>
    <p id="photo-lead" class="lead">{lead(@waits?, @team)}</p>

    <form id="photo-form" phx-change="validate" phx-submit="save">
      <.guide
        :if={!@photo}
        rules={@rules}
        bad={@bad}
        declined={@declined}
        declined_message={@declined_message}
      />
      <.photo_column column={@column} upload={@uploads.file} />
      <.form_actions :if={@placed?} class="mt-6">
        <.button
          id="photo-save"
          variant={if @warnings == [], do: :success, else: :default}
          phx-disable-with="Adding…"
        >
          Add photo
        </.button>
      </.form_actions>
    </form>
    """
  end

  def render(assigns) do
    assigns = assign_shown(assigns)

    ~H"""
    <.breadcrumbs :if={@own?}>
      <:item label="Your membership" path={~p"/teams/#{@team}/me"} />
      <:item label={@page_title} />
    </.breadcrumbs>
    <.breadcrumbs :if={!@own?}>
      <:item label="Members" path={~p"/teams/#{@team}/members"} />
      <:item label={@member.name} path={~p"/teams/#{@team}/members/#{@member.id}"} />
      <:item label={if @waiting, do: "New photo", else: "Change photo"} />
    </.breadcrumbs>
    <h1 class="title">{@page_title}</h1>
    <p :if={@waits?} id="photo-lead" class="lead">{lead(@waits?, @team)}</p>

    <form id="photo-form" phx-change="validate" phx-submit="save">
      <div class="cert-layout">
        <div class="cert-layout-file">
          <.photo_column column={@column} upload={@uploads.file} />
        </div>
        <aside :if={!@placed? and !@busy?} class="cert-layout-panel photo-guide-first">
          <section :if={@member.has_photo} id="photo-now" class="mb-8">
            <h2 class="subheading">{now_heading(@own?, @team)}</h2>
            <div class="photo-card">
              <img
                id="photo-now-image"
                src={Web.MemberPhoto.path(@team, @member)}
                alt={if @own?, do: "Your photo", else: "#{@member.name}'s photo"}
                data-hide-on-error
              />
            </div>
            <div :if={!@own?} class="flex flex-wrap items-center gap-4 mt-2">
              <.a
                id="download-photo"
                href={~p"/teams/#{@team}/members/#{@member.id}/image/original"}
              >Download original photo</.a>
              <.button
                :if={@clean_up_available?}
                id="clean-up-photo"
                type="button"
                phx-click="clean-up-photo"
                phx-disable-with="Reading…"
              >
                Clean up this photo
              </.button>
            </div>
          </section>
          <.guide rules={@rules} bad={@bad} declined={@declined} declined_message={@declined_message} />
          <.form_actions :if={@back}>
            <.button id="photo-cancel" navigate={@back}>Cancel</.button>
            <:trailing :if={@removable?}>
              <.button
                id="remove-photo"
                type="button"
                variant={:danger}
                phx-click="remove-photo"
                phx-disable-with="Removing…"
                data-confirm={remove_question(@member, @team)}
              >
                Remove photo
              </.button>
            </:trailing>
          </.form_actions>
        </aside>
        <aside :if={@placed?} class={["cert-layout-panel", @busy? && "hidden"]}>
          <section id="photo-preview-section">
            <h2 class="subheading">{new_heading(@team)}</h2>
            <Web.MemberPhoto.preview id={"#{@place_id}-preview"} src={@shown.src} />
            <p class="hint mt-2">{preview_hint(@own?, @member, @team)}</p>
          </section>
          <section :if={@waiting && @member.has_photo} id="photo-now" class="mt-8">
            <h2 class="subheading">{now_heading(false, @team)}</h2>
            <div class="photo-card">
              <img
                id="photo-now-image"
                src={Web.MemberPhoto.path(@team, @member)}
                alt={"#{@member.name}'s photo"}
                data-hide-on-error
              />
            </div>
          </section>
          <section id="photo-save-section" class="mt-8">
            <p class="hint mb-2">{save_hint(@waits?, @member, @team)}</p>
            <.form_actions>
              <.button
                id="photo-save"
                variant={if @warnings == [], do: :success, else: :default}
                phx-disable-with={save_wait(@waits?, @waiting)}
              >
                {save_label(@waits?, @waiting)}
              </.button>
              <.button :if={@back} id="photo-cancel" navigate={@back}>Cancel</.button>
            </.form_actions>
          </section>
        </aside>
      </div>
    </form>
    """
  end

  # What every render needs: the guide's rules, which photo the square shows, and the id
  # the square and its preview share, which changes with a new photo or the switch.
  defp assign_shown(assigns) do
    assigns =
      if assigns.clean_up_available?,
        do: assign(assigns, rules: @clean_up_rules, bad: List.delete(@bad, @busy_background)),
        else: assign(assigns, rules: @rules, bad: @bad)

    %{member: member, own?: own?} = assigns
    shown = assigns.photo && shown(assigns)
    placed? = assigns.photo != nil and !assigns.cleaning?
    reading? = assigns.uploads.file.entries != []

    place_id = "photo-place-#{assigns.photo_count}-#{shape(assigns)}"

    keys = [
      :photo,
      :cleaning?,
      :warnings,
      :own?,
      :token,
      :clean_up?,
      :cleaned,
      :clean_up_available?,
      :waiting
    ]

    column =
      assigns
      |> Map.take(keys)
      |> Map.merge(%{
        shown: shown,
        shape: shape(assigns),
        placed?: placed?,
        place_id: place_id,
        reading?: reading?
      })

    assign(assigns,
      shown: shown,
      placed?: placed?,
      busy?: reading? or assigns.cleaning?,
      place_id: place_id,
      column: column,
      removable?: !own? and member.has_photo,
      declined_message:
        assigns.declined &&
          Web.MemberPhoto.decline_message(assigns.declined, assigns.team, DateTime.utc_now())
    )
  end

  attr :column, :map, required: true, doc: "what the page knows of the photo, from assign_shown/1"
  attr :upload, :any, required: true

  # The photo's column, on both layouts: the box to drop a photo in, or the photo with
  # its tools and the buttons that pick another. A photo dropped or pasted anywhere on it
  # replaces the one there. A photo that waits (#1029) is the member's: nothing picks
  # another, so the column takes no drop and has no buttons.
  defp photo_column(assigns) do
    assigns = assign(assigns, assigns.column)

    ~H"""
    <div
      id="photo-pick"
      class="photo-pick photo-edit"
      phx-hook={!@waiting && "PhotoPick"}
      phx-drop-target={!@waiting && @upload.ref}
    >
      <div :if={!@waiting} id="photo-camera" phx-update="ignore">
        <div data-camera class="photo-camera" hidden>
          <p id="photo-camera-hint" class="hint mb-2">{camera_hint(@own?)}</p>
          <div class="photo-camera-picture">
            <video class="photo-camera-video" playsinline muted></video>
            <svg class="photo-place-oval" viewBox="0 0 100 100" aria-hidden="true">
              <ellipse class="photo-place-oval-edge" cx="50" cy="40" rx="21" ry="26" />
              <ellipse class="photo-place-oval-line" cx="50" cy="40" rx="21" ry="26" />
            </svg>
          </div>
          <div class="flex flex-wrap gap-2 mt-4">
            <.button
              id="photo-camera-shoot"
              type="button"
              variant={:success}
              data-camera-action="shoot"
            >
              Take photo
            </.button>
            <.button id="photo-camera-cancel" type="button" data-camera-action="cancel">
              Cancel
            </.button>
          </div>
        </div>
      </div>

      <div :if={!@photo and !@reading?}>
        <p id="photo-pick-hint" class="hint mb-2">
          Take one, or select one. Next, you place the face in the oval.
        </p>
        <div id="photo-drop" class="photo-drop">
          <svg viewBox="0 0 100 100" aria-hidden="true">
            <ellipse cx="50" cy="40" rx="21" ry="26" />
          </svg>
          <div class="photo-drop-body">
            <span class="photo-drop-text">Drop a photo here, or paste one.</span>
            <div class="flex flex-wrap gap-2">
              <.button
                id="photo-take"
                type="button"
                variant={:success}
                data-photo-pick="camera"
              >
                Take a photo
              </.button>
              <.button id="photo-select" type="button" data-photo-pick="file">Select a photo</.button>
            </div>
          </div>
        </div>
        <p class="hint mt-2">A JPEG, PNG, WebP, or HEIC, up to 10 MB.</p>
        <p :if={@clean_up_available?} id="photo-clean-up-line" class="hint mt-2">
          {clean_up_line(@own?)}
        </p>
      </div>

      <.busy_photo :if={@reading?} id="photo-reading" entry={hd(@upload.entries)}>
        Reading the photo…
      </.busy_photo>
      <.busy_photo :if={!@reading? and @cleaning?} id="photo-cleaning" src={@photo && @photo.src}>
        Cleaning up…
      </.busy_photo>

      <%!-- Hidden, not gone, while another photo reads: one that cannot be read leaves
        this one where it was placed. --%>
      <div :if={@placed?} id="photo-placed" class={@reading? && "hidden"}>
        <.banner
          :if={@warnings != []}
          id="photo-warnings"
          kind={:warning}
          title={warnings_title(@warnings)}
          class="mb-4"
        >
          <p :for={warning <- @warnings} id={"photo-warning-#{warning_key(warning)}"}>
            <strong :if={length(@warnings) > 1}>{warning_label(warning)}.</strong>
            {warning_text(warning, @own?)}
          </p>
        </.banner>
        <span id="photo-place-label" class={["label", if(@token, do: "block", else: "sr-only")]}>
          Photo
        </span>
        <p
          :if={@shape == :taken or @warnings == []}
          id="photo-place-hint"
          class="hint mb-2"
        >
          {place_hint(@shape, @own?)}
        </p>
        <img
          :if={@shape == :cleaned}
          id={@place_id}
          class="photo-cleaned"
          src={@shown.src}
          alt={if @own?, do: "Your photo, cleaned up", else: "The photo, cleaned up"}
          width={@shown.width}
          height={@shown.height}
        />
        <%!-- A new photo is a new element, and so is the other side of the Clean up
          switch, so each starts again from where it is placed. --%>
        <Web.MemberPhoto.place
          :if={@shape == :taken}
          id={@place_id}
          src={@shown.src}
          width={@shown.width}
          height={@shown.height}
          placed={@shown.placed}
          label_id="photo-place-label"
          hint_id="photo-place-hint"
          preview_id={if !@token, do: "#{@place_id}-preview"}
        />
        <.switch
          :if={@cleaned}
          id="photo-clean-up"
          label="Clean up"
          checked={@clean_up?}
          phx-click="clean-up"
          class="mt-4"
        >
          {clean_up_hint(@own?)}
        </.switch>

        <%!-- SAR Duty warns and never blocks: with a warning, picking another leads. --%>
        <div :if={!@waiting} id="photo-another" class="mt-6">
          <div class="flex flex-wrap gap-2">
            <.button
              id="photo-take-another"
              type="button"
              variant={if @warnings != [], do: :success, else: :default}
              data-photo-pick="camera"
            >
              Take another photo
            </.button>
            <.button
              id="photo-select-another"
              type="button"
              variant={if @warnings != [], do: :success, else: :default}
              data-photo-pick="file"
            >
              Select another photo
            </.button>
          </div>
          <p class="hint mt-2 photo-drop-text">Or drop or paste one on the photo.</p>
        </div>
      </div>

      <.live_file_input :if={!@waiting} upload={@upload} class="hidden" />
    </div>
    """
  end

  attr :rules, :list, required: true
  attr :bad, :list, required: true
  attr :declined, :any, required: true
  attr :declined_message, :string, default: nil

  # What makes a good ID photo: one drawn example beside the rules, then what does not
  # work. A member's last photo declined shows above it.
  defp guide(assigns) do
    ~H"""
    <div id="photo-guide">
      <.warning_text :if={@declined} id="photo-declined" class="mb-6">
        Your last photo was declined.
        <span :if={@declined_message} id="photo-declined-message" class="block">
          {@declined_message}
        </span>
      </.warning_text>

      <h2 class="subheading">What works</h2>
      <div id="photo-guide-good" class="photo-guide">
        <span class="photo-guide-example">
          <img src={~p"/images/photo-guide-good.svg"} alt="" width="112" height="112" />
          <span class="photo-guide-mark is-good"><.icon name="check" size={:sm} /></span>
        </span>
        <ul>
          <li :for={rule <- @rules}>{rule}</li>
        </ul>
      </div>

      <h2 class="subheading">What does not</h2>
      <ul id="photo-guide-bad" class="photo-guide-bad">
        <li :for={{file, text} <- @bad}>
          <span class="photo-guide-example block">
            <img src={~p"/images/#{file}"} alt="" width="112" height="112" />
            <span class="photo-guide-mark is-bad"><.icon name="x" size={:sm} /></span>
          </span>
          {text}
        </li>
      </ul>
    </div>
    """
  end

  defp cards?(%Team{id_cards_enabled: cards?}), do: cards?

  # A photo that waits, on the email's link and on a member's own page.
  defp lead(false, _team), do: nil

  defp lead(true, team) do
    if cards?(team),
      do: "#{team.name} puts it on your ID card. A team admin checks it first.",
      else: "#{team.name} uses it as your photo. A team admin checks it first."
  end

  defp now_heading(own?, team) do
    cond do
      !cards?(team) -> "Photo now"
      own? -> "On your ID card now"
      true -> "On the ID card now"
    end
  end

  defp new_heading(team), do: if(cards?(team), do: "On the ID card", else: "New photo")

  defp preview_hint(own?, member, team) do
    whose = if own?, do: "your", else: "#{Member.first_name(member)}'s"

    if cards?(team),
      do: "As #{whose} ID card and Wallet pass will show it.",
      else: "How #{whose} photo will look."
  end

  # `waits?`: a member's own, which a team admin checks. Otherwise it is the member's
  # photo at once, a team admin's own included.
  defp save_hint(true, _member, team) do
    if cards?(team),
      do: "A team admin checks it before your ID card shows it.",
      else: "A team admin checks it before it becomes your photo."
  end

  defp save_hint(false, member, team) do
    becomes = "It becomes #{Member.first_name(member)}'s photo."

    if cards?(team),
      do: "#{becomes} Phones that hold their ID card get it within a minute.",
      else: becomes
  end

  defp remove_question(member, team) do
    question = "Remove #{member.name}'s photo?"

    if cards?(team),
      do: "#{question} Their ID card shows a placeholder until you add one.",
      else: question
  end

  defp save_label(true, _waiting), do: "Add photo"
  defp save_label(false, %MemberPhoto{}), do: "Accept photo"
  defp save_label(false, nil), do: "Save photo"

  defp save_wait(true, _waiting), do: "Adding…"
  defp save_wait(false, %MemberPhoto{}), do: "Accepting…"
  defp save_wait(false, nil), do: "Saving…"

  # Clean up's words, for a member adding their own (`own?`) and for a team admin adding
  # a member's.
  defp clean_up_line(true),
    do:
      "SAR Duty cleans it up: it removes the background and centres your face. You see the result before anyone else does."

  defp clean_up_line(false),
    do:
      "SAR Duty cleans it up: it removes the background and centres the face. You see the result before you save it."

  defp camera_hint(true), do: "Face the camera, with your face in the oval."
  defp camera_hint(false), do: "Have them face the camera, with their face in the oval."

  defp place_hint(:cleaned, _own?), do: "Cleaned up and ready."
  defp place_hint(:taken, true), do: "Move or zoom it so your face fills the oval."
  defp place_hint(:taken, false), do: "Move or zoom it so the face fills the oval."

  defp clean_up_hint(true),
    do: "Removes the background and centres your face. Turn it off to use your photo as it is."

  defp clean_up_hint(false),
    do: "Removes the background and centres the face. Turn it off to use the photo as it is."

  defp warning_key({:faces, _count}), do: "faces"
  defp warning_key(:no_face), do: "no-face"
  defp warning_key(:dark), do: "dark"

  defp warnings_title([warning]), do: warning_label(warning)
  defp warnings_title(_warnings), do: "Check this photo"

  defp warning_label({:faces, count}),
    do: Service.Format.count(count, one: "%d face found", many: "%d faces found")

  defp warning_label(:no_face), do: "No face found"
  defp warning_label(:dark), do: "Too dark"

  defp warning_text({:faces, _count}, own?),
    do: "Take one with only #{if own?, do: "you", else: "the member"} in it."

  defp warning_text(:no_face, _own?),
    do: "Select another photo, or turn off Clean up and place it yourself."

  defp warning_text(:dark, _own?), do: "Take another in daylight or a bright room."
end
