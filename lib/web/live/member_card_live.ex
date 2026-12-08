defmodule Web.MemberCardLive do
  use Web, :live_view_app_layout

  import Web.Components.MemberPage
  import Web.Components.MemberSidebar, only: [load_sidebar: 1]

  alias App.Model.Endorsement
  alias App.Model.Member
  alias App.Model.MemberCard
  alias App.Model.MemberPhoto
  alias App.Model.PassRegistration
  alias App.Model.Team
  alias App.Operation.AcceptMemberPhoto
  alias App.Operation.AskForPhoto
  alias App.Operation.BuildApplePass
  alias App.Operation.BuildCardQualifications
  alias App.Operation.BuildGooglePass
  alias App.Operation.CancelMemberCard
  alias App.Operation.CheckMemberPhoto
  alias App.Operation.DeclineMemberPhoto
  alias App.Operation.IssueMemberCard
  alias App.Operation.RefreshMemberCard
  alias App.Operation.SendMemberCard
  alias App.Repo

  # A phone fetching the pass, or the card's job making it or emailing it, ticks the tab
  # over. The topic is by the URL's member id, but the message carries nothing; the card
  # is looked up through the team.
  def mount(params, _session, socket) do
    if connected?(socket),
      do: Phoenix.PubSub.subscribe(App.PubSub, MemberCard.pass_topic(params["id"]))

    {:ok, socket}
  end

  def handle_params(params, _uri, socket) do
    team = socket.assigns.current_team
    member = team |> Member.find!(params["id"]) |> Repo.preload([:team])
    now = DateTime.utc_now()

    socket =
      socket
      |> assign(:page_title, "#{member.name} · ID card")
      |> assign_member(member)
      |> load_sidebar()
      |> assign_card(MemberCard.find_current(team, member))
      |> assign(:qualifications, BuildCardQualifications.call(team, member, now))
      |> assign(:endorsements_on_card?, Endorsement.any_on_card?(team.id))
      |> assign(:now, now)
      |> assign(:declining?, false)
      |> assign(:next_photos, [])
      |> assign_photo()

    # Fix the framing accepts on its own page, then comes back here to the queue.
    socket = if params["decided"], do: assign_next_photos(socket), else: socket
    {:noreply, socket}
  end

  # With Member photos on (#1028), the tab is the home of the member's photo: the one
  # they added that waits for a check (#1029), their open ask (#1030), so two team admins
  # do not both ask, and whether they can be asked.
  defp assign_photo(socket) do
    %{current_team: team, member: member, now: now} = socket.assigns

    if Team.member_photos?(team) do
      [ask_row] = AskForPhoto.load_plan(team, [member], now)

      assign(socket,
        waiting: MemberPhoto.waiting_for_member(member),
        ask: AskForPhoto.open_for(team, member, now),
        ask_row: ask_row
      )
    else
      assign(socket, waiting: nil, ask: nil, ask_row: nil)
    end
  end

  # Issue ID card, for a member with no card: a new code, and its email queued. The page
  # shows the new card and its Emailed row, so no message. The photo is checked live
  # first, so one added a minute ago counts (#1012).
  def handle_event("issue", _params, socket) do
    %{current_team: team, member: member} = socket.assigns
    member = CheckMemberPhoto.call(member)
    socket = assign_member(socket, member)

    case SendMemberCard.issue(team, member, DateTime.utc_now()) do
      {:ok, _card} -> {:noreply, reload_card(socket)}
      {:error, :id_cards_off} -> {:noreply, put_flash(socket, :error, id_cards_off(team))}
      {:error, :no_photo} -> {:noreply, put_flash(socket, :error, no_photo(member))}
      {:error, :not_active} -> {:noreply, socket}
    end
  end

  # Refresh ID card (#1012): the phones holding the card download it again, with the
  # photo, name, and standing as the team's records have them now.
  def handle_event("refresh", _params, socket) do
    %{current_team: team, member: member} = socket.assigns

    socket =
      case RefreshMemberCard.call(team, member, DateTime.utc_now()) do
        {:ok, _card} ->
          put_flash(
            socket,
            :info,
            "#{member.name}'s ID card refreshed. Phones that hold it get it within a minute."
          )

        {:error, :no_card} ->
          socket
      end

    {:noreply, reload_card(socket)}
  end

  # Cancel ID card (#964, #1012), for any card. A lost phone takes Cancel, then Issue ID
  # card, which the tab shows next.
  def handle_event("cancel", _params, socket) do
    %{current_team: team, current_user: user, member: member} = socket.assigns

    socket =
      case CancelMemberCard.call(team, member, user, DateTime.utc_now()) do
        {:ok, _cards} -> put_flash(socket, :info, "#{member.name}'s ID card cancelled.")
        {:error, :no_card} -> socket
      end

    {:noreply, reload_card(socket)}
  end

  def handle_event("email", _params, socket) do
    %{current_team: team, member: member} = socket.assigns

    socket =
      case SendMemberCard.email(team, member, DateTime.utc_now()) do
        {:ok, _card} -> put_flash(socket, :info, "Sending the ID card to #{member.email}.")
        {:error, :no_email} -> put_flash(socket, :error, "#{member.name} has no email.")
        {:error, :no_card} -> socket
      end

    {:noreply, reload_card(socket)}
  end

  # Accept photo (#1029), where the member placed it. Fix the framing opens Change photo
  # to move it first.
  def handle_event("accept-photo", _params, %{assigns: %{waiting: %MemberPhoto{}}} = socket) do
    %{current_team: team, current_user: user, waiting: photo} = socket.assigns
    placed = MemberPhoto.placed(photo)

    socket =
      case AcceptMemberPhoto.call(team, photo, placed, photo.clean_up, user, DateTime.utc_now()) do
        {:ok, _accepted} ->
          put_flash(socket, :info, "Photo accepted.")

        {:error, :decided} ->
          put_flash(socket, :error, no_longer_waiting())

        {:error, text} when is_binary(text) ->
          put_flash(socket, :error, text)

        {:error, _reason} ->
          put_flash(socket, :error, "SAR Duty cannot read this photo. Decline it instead.")
      end

    {:noreply, socket |> reload_photo() |> assign_next_photos()}
  end

  # Decline photo asks first, in a dialog that takes a message for the member.
  def handle_event("decline-photo", _params, socket),
    do: {:noreply, assign(socket, :declining?, true)}

  def handle_event("close-decline", _params, socket),
    do: {:noreply, assign(socket, :declining?, false)}

  def handle_event("decline", params, %{assigns: %{waiting: %MemberPhoto{}}} = socket) do
    %{current_team: team, current_user: user, waiting: photo} = socket.assigns

    socket =
      case DeclineMemberPhoto.call(team, photo, params["message"], user, DateTime.utc_now()) do
        {:ok, _declined} ->
          put_flash(socket, :info, "Photo declined.")

        {:error, :decided} ->
          put_flash(socket, :error, no_longer_waiting())

        {:error, _changeset} ->
          put_flash(socket, :error, "Keep the message under 300 characters.")
      end

    {:noreply, socket |> assign(:declining?, false) |> reload_photo() |> assign_next_photos()}
  end

  # Ask for a photo (#1030). Who can be asked is worked out again, never taken from the
  # page.
  def handle_event("ask-photo", _params, socket) do
    %{current_team: team, current_user: user, member: member, ask_row: row} = socket.assigns
    acknowledged = Web.PhotoAsk.acknowledged(row)

    socket =
      case AskForPhoto.call(team, user, [member.id], acknowledged, DateTime.utc_now()) do
        {:ok, [_ask]} ->
          put_flash(socket, :info, "Asked #{member.name} for a photo.")

        {:ok, []} ->
          put_flash(socket, :error, "#{member.name} cannot be asked.")

        {:error, {:asked_since, rows}} ->
          put_flash(socket, :error, Web.PhotoAsk.asked_since(rows))
      end

    {:noreply, reload_photo(socket)}
  end

  # A photo event with nothing waiting: decided in another tab since this one rendered.
  def handle_event(event, _params, socket) when event in ["accept-photo", "decline"],
    do:
      {:noreply,
       socket |> put_flash(:error, no_longer_waiting()) |> reload_photo() |> assign_next_photos()}

  def handle_info(message, socket)
      when message in [:pass_fetched, :wallet_changed, :card_changed],
      do: {:noreply, reload_card(socket)}

  # Swoosh's test adapter sends each email to the process that sent it.
  def handle_info(_message, socket), do: {:noreply, socket}

  # Once a team is in an organization, its organization admins turn cards on (#512).
  defp id_cards_off(%{organization_id: nil}),
    do: "A SAR Duty site admin turns them on after checking your team. Ask one to turn them on."

  defp id_cards_off(_team), do: "Your organization admins turn them on. Ask one to turn them on."

  # No words name D4H or Records, so one sentence fits both kinds of team.
  defp no_photo(member), do: "#{member.name} has no photo. Add one, then try again."

  defp no_longer_waiting,
    do:
      "This photo is no longer waiting. Another team admin decided it, or the member added another."

  # After a photo is decided or asked for: the member, whose photo may be new, the tab's
  # count, the card, and what waits now.
  defp reload_photo(socket) do
    %{current_team: team, member: member} = socket.assigns
    member = team |> Member.find!(member.id) |> Repo.preload([:team])

    socket
    |> assign_member(member)
    |> load_sidebar()
    |> assign(:now, DateTime.utc_now())
    |> assign_photo()
    |> reload_card()
  end

  # Once a photo is decided, the others that wait, oldest first: checking them is a short
  # queue with no list to go back to.
  defp assign_next_photos(socket) do
    %{current_team: team, member: member, now: now} = socket.assigns
    waiting = team |> MemberPhoto.get_waiting(now) |> Enum.reject(&(&1.member_id == member.id))
    assign(socket, :next_photos, waiting)
  end

  # The member, and whether they are in good standing.
  defp assign_member(socket, member),
    do: assign(socket, member: member, active?: Member.good_standing?(member, DateTime.utc_now()))

  defp reload_card(socket) do
    %{current_team: team, member: member} = socket.assigns
    assign_card(socket, MemberCard.find_current(team, member))
  end

  defp assign_card(socket, card) do
    %{current_team: team, member: member} = socket.assigns
    phones = if card, do: PassRegistration.count_holding(card), else: 0
    revoked_at = if !card, do: MemberCard.last_revoked_at(team, member)

    assign(socket,
      card: card,
      phones: phones,
      revoked_at: revoked_at,
      image_path: card && card_image_path(card)
    )
  end

  defp wallet?, do: BuildApplePass.configured?() or BuildGooglePass.configured?()

  def render(assigns) do
    ~H"""
    <.member_page
      current_member={@current_member}
      member={@member}
      tab={:card}
      last_attended_at={@last_attended_at}
      standing={@standing}
      milestones={@milestones}
      equipment={@equipment}
      fields?={@fields?}
      maps_app={@current_user.maps_app}
      team_admin?={@team_admin?}
      photo_waiting?={@photo_waiting?}
    >
      <.waiting_photo
        :if={@waiting}
        photo={@waiting}
        member={@member}
        service={@service}
        timezone={@current_team.timezone}
      />
      <.next_photo
        :if={!@waiting && @next_photos != []}
        team={@current_team}
        photos={@next_photos}
      />
      <.banner
        :if={!@current_team.id_cards_enabled}
        id="id-cards-off"
        kind={:danger}
        title="ID cards are off"
      >
        {id_cards_off(@current_team)}
      </.banner>
      <.card_content
        :if={@current_team.id_cards_enabled}
        card={@card}
        member={@member}
        active?={@active?}
        standing={@standing}
        qualifications={@qualifications}
        endorsements_on_card?={@endorsements_on_card?}
        phones={@phones}
        image_path={@image_path}
        revoked_at={@revoked_at}
        every_member_card?={@current_team.every_member_card}
        member_logins?={@current_team.member_logins}
        photos?={Team.member_photos?(@current_team)}
        ask={ask_attrs(assigns)}
        service={@service}
      />
      <div :if={!@current_team.id_cards_enabled and Team.member_photos?(@current_team)}>
        <.add_photo :if={!@member.has_photo} member={@member} ask={ask_attrs(assigns)} />
        <.ask_button :if={@member.has_photo} ask={ask_attrs(assigns)} />
      </div>
      <p :if={@ask} id="photo-asked" class="hint mt-4">
        {asked_text(@ask, @current_team.timezone)}
        <span :if={@ask.ask.email_status == :failed} id="photo-ask-failed">
          The email did not send.{if @ask_row.reason == nil, do: " Ask again."}
        </span>
      </p>
      <p :if={@ask_row && @ask_row.reason == :no_email} id="ask-photo-why" class="hint mt-4">
        {@member.name} {Web.PhotoAsk.why_not(@ask_row)}.
      </p>
      <.confirm_dialog
        :if={@declining?}
        id="decline-photo-dialog"
        phx-hook="AskDialog"
        phx-mounted={JS.ignore_attributes(["open"])}
        data-confirm-event="decline"
        data-cancel-event="close-decline"
        question={"Decline #{@member.name}'s photo?"}
        body={decline_body(@ask_row)}
        action="Decline photo"
        variant={:danger}
      >
        <div class="confirm-dialog-field">
          <label for="decline-message">A message (optional)</label>
          <textarea id="decline-message" name="message" rows="3" maxlength="300"></textarea>
        </div>
      </.confirm_dialog>
    </.member_page>
    """
  end

  # What the Ask for a photo button needs, or nil where there is none: with Member photos
  # off, and for a member nobody asks, who is retiring, retired, or not a person.
  defp ask_attrs(%{ask_row: %{reason: reason} = row} = assigns) when reason in [nil, :no_email] do
    confirm =
      if reason == nil,
        do: Web.PhotoAsk.confirm(row, assigns.now, assigns.current_team.timezone),
        else: %{}

    %{disabled?: reason != nil, confirm: confirm}
  end

  defp ask_attrs(_assigns), do: nil

  # Who asked and when, or who declined: a decline asks for another photo (#1028).
  defp asked_text(%{ask: %{declined: true} = ask, asked_by: who}, timezone),
    do:
      "#{who} declined their photo on #{Service.Format.date_short(ask.asked_at, timezone)}, and asked for another."

  defp asked_text(%{ask: ask, asked_by: who}, timezone),
    do: "#{who} asked for a photo on #{Service.Format.date_short(ask.asked_at, timezone)}."

  defp decline_body(%{reason: nil, member: member}),
    do: "#{Member.first_name(member)} gets an email with a link to add another. No login needed."

  defp decline_body(%{reason: :no_email, member: member}),
    do:
      "#{Member.first_name(member)} has no email, so sees it on their Dashboard and Your membership."

  defp decline_body(%{member: member} = row),
    do: "#{Member.first_name(member)} #{Web.PhotoAsk.why_not(row)} for another."

  attr :photo, :map, required: true
  attr :member, :map, required: true
  attr :service, :string, required: true
  attr :timezone, :string, required: true

  # The photo the member added (#1029), beside the one on their card now. Accept sends
  # it as they placed it; Fix the framing opens it in Change photo first.
  defp waiting_photo(assigns) do
    ~H"""
    <.banner id="photo-waiting" class="mb-6" title="A new photo is waiting">
      <div class="flex flex-wrap items-start gap-6">
        <div id="photo-compare" class="photo-compare">
          <figure :if={@member.has_photo}>
            <img id="photo-on-card" src={Web.MemberPhoto.path(@member.team, @member)} alt="" />
            <figcaption>
              {if @member.team.id_cards_enabled, do: "On the card now", else: "Now"}
            </figcaption>
          </figure>
          <figure>
            <img
              id="photo-new"
              src={Web.MemberPhoto.waiting_path(@member.team, @photo, :placed)}
              alt=""
            />
            <figcaption>New</figcaption>
          </figure>
        </div>
        <div class="measure">
          <p id="photo-waiting-text">
            {Member.first_name(@member)} added it on {Service.Format.date_short(
              @photo.inserted_at,
              @timezone
            )}. Accept it and it becomes their photo in {@service}{if @member.team.id_cards_enabled,
              do: ", and on their ID card"}.
          </p>
          <div class="flex flex-wrap items-center gap-3">
            <.button
              id="photo-accept"
              variant={:success}
              phx-click="accept-photo"
              phx-disable-with="Accepting…"
            >
              Accept photo
            </.button>
            <.button id="photo-decline" phx-click="decline-photo">Decline photo</.button>
            <.a
              id="photo-fix"
              navigate={Web.MemberPhotoLive.waiting_path(@member.team, @member)}
            >Fix the framing</.a>
          </div>
        </div>
      </div>
    </.banner>
    """
  end

  attr :team, :map, required: true
  attr :photos, :list, required: true, doc: "the photos still waiting, oldest first"

  defp next_photo(assigns) do
    assigns = assign(assigns, :next, hd(assigns.photos))

    ~H"""
    <p id="photo-next" class="mb-6">
      {Service.Format.count(length(@photos),
        one: "%d more photo is waiting.",
        many: "%d more photos are waiting."
      )}
      <.a
        id="photo-next-link"
        navigate={~p"/teams/#{@team}/members/#{@next.member_id}/card"}
      >Check {@next.member.name}'s photo</.a>
    </p>
    """
  end

  attr :ask, :any, required: true, doc: "from ask_attrs/1, or nil for no button"

  # Ask for a photo (#1030), in the confirm: no page of its own.
  defp ask_button(assigns) do
    ~H"""
    <.button
      :if={@ask}
      id="ask-photo"
      phx-click="ask-photo"
      phx-disable-with="Asking…"
      disabled={@ask.disabled?}
      {@ask.confirm}
    >
      Ask for a photo
    </.button>
    """
  end

  attr :member, :map, required: true
  attr :ask, :any, required: true

  # A member with no photo, on a team with Member photos on (#1028): the line, and the
  # buttons that open Change photo and ask them for one (#1030).
  defp add_photo(assigns) do
    ~H"""
    <div id="no-photo">
      <p>
        {@member.name} has no photo.{if @member.team.id_cards_enabled, do: " An ID card needs one."}
      </p>
      <div class="flex flex-wrap gap-2">
        <.button
          id="add-photo"
          variant={:primary}
          navigate={Web.MemberPhotoLive.path(@member.team, @member, :card)}
        >
          Add a photo
        </.button>
        <.ask_button ask={@ask} />
      </div>
    </div>
    """
  end

  defp card_content(%{card: nil, active?: false} = assigns) do
    ~H"""
    <p id="no-card">
      {@member.name} is {not_active_text(@standing)}, so they cannot get an ID card.
      <span :if={@revoked_at} id="card-cancelled">
        Their last one was cancelled on {Service.Format.date_short(@revoked_at, @member.team.timezone)}.
      </span>
    </p>
    """
  end

  # No card and no photo, with Member photos on: Add a photo comes before Issue ID card, which
  # would only refuse.
  defp card_content(%{card: nil, photos?: true, member: %{has_photo: false}} = assigns) do
    ~H"""
    <.add_photo member={@member} ask={@ask} />
    """
  end

  defp card_content(%{card: nil} = assigns) do
    ~H"""
    <div id="no-card">
      <p>
        {@member.name} has no ID card.
        <span :if={@revoked_at} id="card-cancelled">
          Their last one was cancelled on {Service.Format.date_short(
            @revoked_at,
            @member.team.timezone
          )}.
        </span>
      </p>
      <div class="flex flex-wrap gap-2">
        <.button id="issue" variant={:primary} phx-click="issue" phx-disable-with="Issuing…">
          Issue ID card
        </.button>
        <.ask_button :if={@photos?} ask={@ask} />
      </div>
    </div>
    """
  end

  defp card_content(assigns) do
    ~H"""
    <div id="card">
      <div class={@active? && "id-card-columns"}>
        <img
          :if={@active?}
          id="card-image"
          src={@image_path}
          alt={"#{@member.name}'s ID card"}
          class="id-card-image"
        />
        <dl>
          <dt>Code</dt>
          <dd class="mono">
            <.a id="card-verify-link" href={verify_url(@card)}>{Web.VerifyHost.host()}/<span id="card-code">{MemberCard.format_code(
              @card.code
            )}</span></.a>
          </dd>
          <dt>Status</dt>
          <dd id="card-status">
            {if @active?,
              do: "Active",
              else: "Not active: #{@member.name} is #{not_active_text(@standing)}"}
          </dd>
          <dt>Issued</dt>
          <dd>{Service.Format.date_short(@card.inserted_at, @member.team.timezone)}</dd>
          <dt :if={@card.email_status}>Emailed</dt>
          <dd :if={@card.email_status} id="card-emailed">
            {emailed_text(@card, @member)}
          </dd>
          <dt>Endorsements</dt>
          <dd id="card-qualifications">
            <div :for={q <- @qualifications}>
              {BuildCardQualifications.describe(q, @member.team.timezone)}
            </div>
            <div :if={@qualifications == [] and @endorsements_on_card?}>None</div>
            <div :if={!@endorsements_on_card?}>
              Your team shows no endorsements on ID cards.
              <.a navigate={~p"/teams/#{@member.team}/endorsements"}>Select endorsements to show</.a>
            </div>
          </dd>
          <dt :if={wallet?()}>Wallet</dt>
          <dd :if={wallet?()}>
            <span id="card-phones">{Web.WalletText.summary(@phones, @card)}</span>
          </dd>
        </dl>
      </div>
      <.form_actions>
        <.button
          :if={@active? && @member.email && wallet?()}
          id="email-pass"
          variant={:primary}
          phx-click="email"
          phx-disable-with="Sending…"
          data-confirm={"Email the ID card to #{@member.email}?"}
        >
          Email ID card
        </.button>
        <.button
          :if={@active? && wallet?()}
          id="refresh-card"
          phx-click="refresh"
          phx-disable-with="Refreshing…"
        >
          Refresh ID card
        </.button>
        <%!-- A card out with the placeholder (#1012): saving a photo refreshes it. --%>
        <.button
          :if={@photos? and !@member.has_photo}
          id="add-photo"
          navigate={Web.MemberPhotoLive.path(@member.team, @member, :card)}
        >
          Add a photo
        </.button>
        <.ask_button :if={@photos?} ask={@ask} />
        <.button
          id="cancel-card"
          variant={:danger}
          phx-click="cancel"
          phx-disable-with="Cancelling…"
          data-confirm={cancel_confirm(@member)}
          data-confirm-warning={cancel_warning(@member, @every_member_card?)}
        >
          Cancel ID card
        </.button>
      </.form_actions>
      <p :if={@active? and wallet?()} id="card-delivery" class="hint">
        {delivery_hint(assigns)}
      </p>
      <p :if={!@active? or !@member.has_photo} id="cancel-card-hint" class="hint">
        {cancel_hint(@member, @active?)}
      </p>
    </div>
    """
  end

  defp cancel_confirm(member),
    do:
      "Cancel #{member.name}'s ID card? Their pass shows Cancelled at once, and " <>
        "#{Web.VerifyHost.host()} says the card was cancelled, with nothing about them."

  # Whether they get a new card, and how (#1012). Every member gets a card is named by
  # what it does, since the confirm is far from the switch.
  defp cancel_warning(member, every_member_card?) do
    case {IssueMemberCard.refusal(member, DateTime.utc_now()), every_member_card?} do
      {nil, true} ->
        "Your team gives every current member an ID card, so they get a new one at the next refresh."

      {nil, false} ->
        "To give them a new one, select Issue ID card."

      {:no_photo, true} ->
        "Your team gives every current member with a photo an ID card, so they get a new one " <>
          "after a photo is added."

      {:no_photo, false} ->
        "To give them a new one, add a photo, then select Issue ID card."

      {:not_active, true} ->
        "Your team gives every current member an ID card, so they get a new one if they come back."

      {:not_active, false} ->
        "If they come back, select Issue ID card to give them a new one."
    end
  end

  # A card that says Not active, or has no photo to verify against.
  defp cancel_hint(member, false = _active?),
    do:
      "#{member.name} can still show the pass until it expires, and it says Not active. " <>
        "Cancel it if they should not have it at all."

  defp cancel_hint(member, true = _active?),
    do:
      "#{member.name} has no photo, so whoever verifies the card cannot match it to them. " <>
        "Add one, then select Refresh ID card."

  # Why a member's card is not active, or why they cannot get one.
  defp not_active_text(:retiring), do: "retiring"
  defp not_active_text(_standing), do: "retired"

  defp emailed_text(%MemberCard{email_status: :sending}, member), do: "Sending to #{member.email}"

  defp emailed_text(%MemberCard{email_status: :sent} = card, member),
    do: "#{Service.Format.date_short(card.emailed_at, member.team.timezone)}, to #{member.email}"

  defp emailed_text(%MemberCard{email_status: :failed}, %Member{email: email} = member)
       when email in [nil, ""],
       do: "Not sent: #{member.name} has no email."

  defp emailed_text(%MemberCard{email_status: :failed}, _member),
    do: "Did not send. Select Email ID card to try again."

  # How the card reaches the member's phone, now that only they add it to Wallet.
  defp delivery_hint(%{member_logins?: true, member: member}),
    do: "#{member.name} adds it to Wallet from Your membership."

  defp delivery_hint(%{member: %{email: nil} = member, service: service}),
    do: "#{member.name} has no email. Add one in #{service} to email the ID card."

  defp delivery_hint(%{member: member}),
    do: "Email it so #{member.name} can add it to Wallet."

  # The card as the member sees it (#1012), drawn from the team's records. Signed once
  # per load, since each signing makes a new link the browser fetches again. The version
  # moves on Refresh ID card, past the picture's 5-minute browser cache.
  defp card_image_path(card) do
    version = if card.pass_updated_at, do: DateTime.to_unix(card.pass_updated_at), else: 0
    Web.CardLinks.path(card) <> "/image?v=#{version}"
  end

  # The card's page on the verify site, the same one its QR code opens.
  defp verify_url(card), do: MemberCard.verify_url(card.code, Web.VerifyHost.url())
end
