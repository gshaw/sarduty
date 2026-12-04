defmodule Web.MemberPhotoCheckLive do
  use Web, :live_view_app_layout

  alias App.Model.Member
  alias App.Model.MemberPhoto
  alias App.Model.Team
  alias App.Operation.AcceptMemberPhoto
  alias App.Operation.CleanUpPhoto
  alias App.Operation.DeclineMemberPhoto
  alias Service.Format
  alias Web.PhotoCollectionLive

  # Check a photo (#1029), /teams/:subdomain/photos/members/:id: a photo a member added
  # of themselves, on the layout Change photo has (#1028). The square starts where the
  # member placed it, with Change photo's tools, so a team admin fixes the framing rather
  # than declining for it. Beside it: the photo as taken and the one on the ID card now,
  # then Accept, which sends the square as it is placed now (AcceptMemberPhoto), and
  # Decline, with a message if they like, which emails the member a link to add another
  # (DeclineMemberPhoto). Either opens the next photo waiting, or Waiting when none is
  # left. Once decided, the page says who decided, and the photo is gone.
  #
  # A photo with a cleaned-up copy (#1031) gets the Clean up switch, where the member
  # left it, while Clean up is available. It picks which of the two photos the square
  # shows: the one the member placed starts where they placed it, the other from the
  # middle. Accept sends what the switch shows.
  def mount(%{"id" => id}, _session, socket) do
    team = socket.assigns.current_team
    if !Team.photos?(team), do: raise(Web.Status.NotFound)
    photo = MemberPhoto.find!(team, id)

    socket
    |> assign(photo: photo, page_title: "Photo from #{photo.member.name}")
    |> assign(clean_up_available?: CleanUpPhoto.available?(), clean_up?: photo.clean_up)
    |> assign_decline_form(Ecto.Changeset.change(photo))
    |> then(&{:ok, &1})
  end

  defp assign_decline_form(socket, changeset),
    do: assign(socket, :decline_form, to_form(changeset, as: "decline"))

  def handle_event("clean-up", _params, socket),
    do: {:noreply, update(socket, :clean_up?, &(!&1))}

  def handle_event("accept", params, socket) do
    %{current_team: team, current_user: user, photo: photo, clean_up?: clean_up?} = socket.assigns
    placed = Service.MemberPhoto.placement(params["photo"] || %{})

    case AcceptMemberPhoto.call(team, photo, placed, clean_up?, user, DateTime.utc_now()) do
      {:ok, _accepted} ->
        {:noreply, done(socket, :info, "Photo accepted.")}

      {:error, :decided} ->
        {:noreply, decided(socket)}

      # The team's records refused it: the photo stays waiting, where it was placed.
      {:error, text} when is_binary(text) ->
        {:noreply, put_flash(socket, :error, text)}

      {:error, _reason} ->
        {:noreply,
         put_flash(socket, :error, "SAR Duty cannot read this photo. Decline it instead.")}
    end
  end

  def handle_event("decline", %{"decline" => %{"decline_message" => message}}, socket) do
    %{current_team: team, current_user: user, photo: photo} = socket.assigns

    case DeclineMemberPhoto.call(team, photo, message, user, DateTime.utc_now()) do
      {:ok, _declined} -> {:noreply, done(socket, :info, "Photo declined.")}
      {:error, :decided} -> {:noreply, decided(socket)}
      {:error, changeset} -> {:noreply, assign_decline_form(socket, changeset)}
    end
  end

  # On to the next photo waiting, oldest first, or the photos that wait when none is.
  defp done(socket, kind, text) do
    team = socket.assigns.current_team

    next =
      case MemberPhoto.get_waiting(team, DateTime.utc_now()) do
        [photo | _rest] -> Web.MemberPhoto.check_path(team, photo)
        [] -> PhotoCollectionLive.view_path(team, :waiting)
      end

    socket |> put_flash(kind, text) |> push_navigate(to: next)
  end

  # Decided since the page opened, or the member added another, which replaced it.
  defp decided(socket) do
    done(
      socket,
      :error,
      "This photo is no longer waiting. Another team admin decided it, or the member added another."
    )
  end

  # Where the square starts on the photo the switch shows: where the member placed it,
  # on the photo they placed, and the middle square on the other.
  defp start(photo, shape) do
    if shape == MemberPhoto.shape(photo, photo.clean_up),
      do: MemberPhoto.placed(photo),
      else: photo |> MemberPhoto.size(shape) |> Service.MemberPhoto.face_placement(nil)
  end

  def render(assigns) do
    shape = MemberPhoto.shape(assigns.photo, assigns.clean_up?)
    {width, height} = MemberPhoto.size(assigns.photo, shape)
    assigns = assign(assigns, shape: shape, width: width, height: height)

    ~H"""
    <.breadcrumbs>
      <:item label="Photos" path={PhotoCollectionLive.view_path(@current_team, :members)} />
      <:item label={@page_title} />
    </.breadcrumbs>
    <h1 class="title">Photo from {@photo.member.name}</h1>

    <div class="cert-layout photo-check">
      <div class="cert-layout-file">
        <%!-- Accept, in the panel, sends this form: the square as it is placed now. --%>
        <form :if={@photo.status == :waiting} id="accept-form" class="photo-edit" phx-submit="accept">
          <span id="photo-place-label" class="sr-only">Photo</span>
          <p id="photo-place-hint" class="hint mb-2">Move or zoom it so the face fills the oval.</p>
          <%!-- Each side of the Clean up switch is its own element, so it starts again. --%>
          <Web.MemberPhoto.place
            id={"photo-place-#{@photo.id}-#{@shape}"}
            src={Web.MemberPhoto.waiting_path(@current_team, @photo, @shape)}
            width={@width}
            height={@height}
            placed={start(@photo, @shape)}
            label_id="photo-place-label"
            hint_id="photo-place-hint"
          />
          <.switch
            :if={@clean_up_available? and MemberPhoto.cleaned?(@photo)}
            id="photo-clean-up"
            label="Clean up"
            checked={@clean_up?}
            phx-click="clean-up"
            class="mt-4"
          >
            Removes the background and centres the face. Turn it off to use the photo as {Member.first_name(
              @photo.member
            )} took it.
          </.switch>
        </form>
        <p :if={@photo.status != :waiting} id="photo-file-gone" class="hint">
          SAR Duty deleted its copy of the photo when it was {if @photo.status == :accepted,
            do: "accepted",
            else: "declined"}.
        </p>
      </div>
      <aside class="cert-layout-panel">
        <dl id="photo-details" class="mb-8">
          <dt>Member</dt>
          <dd>
            <.a navigate={~p"/teams/#{@current_team}/members/#{@photo.member_id}"}>{@photo.member.name}</.a>
          </dd>
          <dt>Added</dt>
          <dd>{Format.datetime_short(@photo.inserted_at, @current_team.timezone)}</dd>
          <div :if={@photo.status == :waiting}>
            <dt>Compare</dt>
            <dd>
              <div id="photo-compare" class="photo-compare">
                <figure>
                  <img
                    id="photo-as-taken"
                    src={Web.MemberPhoto.waiting_path(@current_team, @photo, :taken)}
                    alt=""
                  />
                  <figcaption>As taken</figcaption>
                </figure>
                <figure :if={@photo.member.has_photo}>
                  <img
                    id="photo-on-card"
                    src={Web.MemberPhoto.path(@current_team, @photo.member)}
                    alt=""
                  />
                  <figcaption>On the card now</figcaption>
                </figure>
              </div>
            </dd>
          </div>
          <div :if={@photo.status != :waiting}>
            <dt>Status</dt>
            <dd id="photo-status">
              <.badge :if={@photo.status == :declined} kind={:warning}>Declined</.badge>
              <span :if={@photo.status == :accepted}>Accepted</span>
              <span class="hint">
                {Format.datetime_short(@photo.decided_at, @current_team.timezone)}{if @photo.decided_by_user,
                  do: ", #{@photo.decided_by_user.email}"}
              </span>
            </dd>
          </div>
          <div :if={@photo.status == :declined and @photo.decline_message}>
            <dt>Message</dt>
            <dd id="photo-decline-message">{@photo.decline_message}</dd>
          </div>
        </dl>

        <section :if={@photo.status == :waiting} id="photo-accept">
          <h2 class="subheading">Accept</h2>
          <p class="hint">
            It becomes {Member.first_name(@photo.member)}'s photo. Phones that hold their ID card get it within a minute.
          </p>
          <p id="photo-next" class="hint">Then the next photo waiting opens.</p>
          <.form_actions>
            <.button
              id="photo-accept-button"
              form="accept-form"
              variant={:success}
              phx-disable-with="Accepting…"
            >
              Accept photo
            </.button>
          </.form_actions>
        </section>

        <section :if={@photo.status == :waiting} id="photo-decline" class="mt-8">
          <h2 class="subheading">Decline</h2>
          <.form for={@decline_form} id="decline-form" phx-submit="decline">
            <.input
              field={@decline_form[:decline_message]}
              type="textarea"
              rows="2"
              maxlength="300"
              label="A message (optional)"
            >
              {decline_hint(@photo.member)}
            </.input>
            <.form_actions>
              <.button id="photo-decline-button" variant={:danger}>Decline photo</.button>
            </.form_actions>
          </.form>
        </section>
      </aside>
    </div>
    """
  end

  # Where the decline reaches the member: an email with a link, or their pages.
  defp decline_hint(%Member{email: email} = member) when email in [nil, ""],
    do: "#{Member.first_name(member)} has no email, so sees it on their Dashboard and Photos."

  defp decline_hint(member),
    do:
      "#{Member.first_name(member)} gets it by email, with a link to add another. No login needed."
end
