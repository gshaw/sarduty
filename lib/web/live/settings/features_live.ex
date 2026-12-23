defmodule Web.Settings.FeaturesLive do
  use Web, :live_view_app_layout

  import Web.Components.PublishedPDF, only: [needed_banner: 1]
  import Web.Components.TeamSettingsTabs

  alias App.Model.Team
  alias App.Operation.AskForPhoto
  alias App.Operation.GetMembershipLetter
  alias App.Operation.IssueEveryMemberCard
  alias App.Operation.SetTeamFeature
  alias App.Repo
  alias App.Report.BuiltIn
  alias Web.PhotoAsk

  # The team's features, /teams/:subdomain/settings/features: one switch each, saved when
  # flipped. Certificates, chores, and membership letters need member logins, so they sit
  # under it, A to Z.
  # ID cards and Team forms (#1083) are SAR Duty's to turn on, from /admin/teams/:id
  # (App.Operation.SetTeamIdCards, App.Operation.SetTeamForms), so they show only as on
  # or off; a team asks for ID cards. Team forms shows only once on, so no other team
  # learns of it while it's tried. Every member gets a card (#893) sits under ID cards,
  # for a team admin. Member photos (#1028), Files (#1184), and Checklists (#407) need no
  # member logins.
  # Safety reports (#841) aren't offered on SAR Duty Records, which has none.
  def mount(_params, _session, socket) do
    socket
    |> assign(
      page_title: "Team settings · Features",
      reading_whiteboard?: false,
      reading_safety_reports?: false,
      reading_on_call?: false,
      checking_photos?: false
    )
    |> assign_cards()
    |> assign_photo_asks()
    |> assign_letter_needs()
    |> then(&{:ok, &1})
  end

  # What no membership letter can be published without (#1260). A team admin needs it to
  # get one with the switch off too, so only ID cards hide it.
  defp assign_letter_needs(%{assigns: %{current_team: team}} = socket) do
    needed =
      if team.id_cards_enabled,
        do: GetMembershipLetter.missing_settings(team, DateTime.utc_now()),
        else: []

    assign(socket, letter_needs: needed)
  end

  defp assign_photo_asks(%{assigns: %{current_team: team}} = socket) do
    if Team.member_photos?(team) do
      now = DateTime.utc_now()
      assign(socket, photo_asks: AskForPhoto.load_missing(team, now), now: now)
    else
      assign(socket, photo_asks: nil, now: nil)
    end
  end

  # What turning on Every member gets a card would do, who gets no email, and how many
  # get no card for want of a photo.
  defp assign_cards(%{assigns: %{current_team: %Team{id_cards_enabled: true} = team}} = socket) do
    now = DateTime.utc_now()

    assign(socket,
      card_plan: IssueEveryMemberCard.preview(team, now),
      without_email: IssueEveryMemberCard.without_email(team, now),
      without_photo: IssueEveryMemberCard.count_without_photo(team, now)
    )
  end

  defp assign_cards(socket),
    do: assign(socket, card_plan: nil, without_email: [], without_photo: 0)

  def handle_event("set", %{"feature" => "every_member_card"}, socket) do
    %{current_team: team, current_user: user} = socket.assigns
    now = DateTime.utc_now()

    case IssueEveryMemberCard.set(team, !team.every_member_card, user, now) do
      {:ok, team, made} ->
        socket
        |> assign(current_team: team)
        |> assign_cards()
        |> put_flash(:info, every_member_card_message(team, made))
        |> then(&{:noreply, &1})

      {:error, :id_cards_off} ->
        {:noreply,
         put_flash(socket, :error, "ID cards are off. Email support@sarduty.com to ask.")}
    end
  end

  def handle_event("ask-photos", _params, %{assigns: %{photo_asks: %{to_ask: rows}}} = socket) do
    %{current_team: team, current_user: user} = socket.assigns
    ids = Enum.map(rows, & &1.member.id)

    socket =
      case AskForPhoto.ask_missing(team, user, ids, DateTime.utc_now()) do
        {:ok, []} ->
          put_flash(socket, :error, "Everyone with no photo was asked already.")

        {:ok, asks} ->
          put_flash(socket, :info, "Asked #{PhotoAsk.members(length(asks))} for a photo.")

        {:error, :member_photos_off} ->
          socket
          |> assign(current_team: Repo.reload!(team))
          |> put_flash(:error, "Member photos is turned off, so nobody was asked.")
      end

    {:noreply, assign_photo_asks(socket)}
  end

  def handle_event("ask-photos", _params, socket), do: {:noreply, socket}

  # On call turns on once D4H's times are here (#1267), so this waits for them. The other
  # switches answer first and read after.
  def handle_event(
        "set",
        %{"feature" => "on_call"},
        %{assigns: %{current_team: %{on_call_enabled: false}}} = socket
      ) do
    %{current_team: team, current_user: user} = socket.assigns

    socket
    |> assign(reading_on_call?: true)
    |> start_async(:on_call, fn -> SetTeamFeature.start_on_call(team, user) end)
    |> then(&{:noreply, &1})
  end

  def handle_event("set", %{"feature" => name}, socket) do
    %{current_team: team, current_user: user} = socket.assigns
    feature = Enum.find(SetTeamFeature.features(), &(Atom.to_string(&1) == name))

    {:ok, team} = SetTeamFeature.call(team, feature, !on?(team, feature), user)

    socket
    |> assign(current_team: team)
    |> assign_photo_asks()
    |> put_flash(:info, message(team, feature))
    |> read_whiteboard(feature)
    |> read_safety_reports(feature)
    |> check_photos(feature)
    |> then(&{:noreply, &1})
  end

  # Who has a photo comes from the team's records, asked after the switch has answered
  # (#1028). Each answer is stored as it comes, and the night's check asks again.
  defp check_photos(
         %{assigns: %{current_team: %{member_photos_enabled: true} = team}} = socket,
         :member_photos
       ) do
    socket
    |> assign(checking_photos?: true)
    |> start_async(:photos, fn -> SetTeamFeature.check_photos(team, DateTime.utc_now()) end)
  end

  defp check_photos(socket, _feature), do: socket

  # The whiteboard's notes come from D4H, read after the switch has answered.
  defp read_whiteboard(
         %{assigns: %{current_team: %{whiteboard_enabled: true}}} = socket,
         :whiteboard
       ) do
    team = socket.assigns.current_team

    socket
    |> assign(reading_whiteboard?: true)
    |> start_async(:whiteboard, fn -> SetTeamFeature.read_whiteboard(team) end)
  end

  defp read_whiteboard(socket, _feature), do: socket

  # Safety reports come from D4H too. The read's answer sets only whether D4H answers, so
  # a switch turned off while it reads stays off.
  defp read_safety_reports(
         %{assigns: %{current_team: %{safety_reports_enabled: true}}} = socket,
         :safety_reports
       ) do
    team = socket.assigns.current_team

    socket
    |> assign(reading_safety_reports?: true)
    |> start_async(:safety_reports, fn -> SetTeamFeature.read_safety_reports(team) end)
  end

  defp read_safety_reports(socket, _feature), do: socket

  def handle_async(:safety_reports, result, socket) do
    socket = assign(socket, reading_safety_reports?: false)

    case result do
      {:ok, %Team{d4h_safety_reports: d4h}} ->
        team = %{socket.assigns.current_team | d4h_safety_reports: d4h}
        {:noreply, assign(socket, current_team: team)}

      {:exit, _reason} ->
        {:noreply, socket}
    end
  end

  def handle_async(:on_call, result, socket) do
    team = Repo.reload!(socket.assigns.current_team)
    socket = assign(socket, reading_on_call?: false, current_team: team)

    case result do
      {:ok, {:ok, _team}} ->
        {:noreply, put_flash(socket, :info, message(team, :on_call))}

      {:ok, {:error, text}} ->
        {:noreply, put_flash(socket, :error, text)}

      {:exit, _reason} ->
        {:noreply, put_flash(socket, :error, "On call is still off. Try again.")}
    end
  end

  def handle_async(:whiteboard, result, socket) do
    socket = assign(socket, reading_whiteboard?: false)

    case result do
      {:ok, team} -> {:noreply, assign(socket, current_team: team)}
      {:exit, _reason} -> {:noreply, socket}
    end
  end

  def handle_async(:photos, _result, socket),
    do: {:noreply, socket |> assign(checking_photos?: false) |> assign_photo_asks()}

  defp on?(team, :member_logins), do: team.member_logins
  defp on?(team, :chores), do: team.chores_enabled
  defp on?(team, :certificates), do: team.certificates_enabled
  defp on?(team, :membership_letters), do: team.membership_letters_enabled
  defp on?(team, :whiteboard), do: team.whiteboard_enabled
  defp on?(team, :travel), do: team.travel_enabled
  defp on?(team, :member_photos), do: team.member_photos_enabled
  defp on?(team, :on_call), do: team.on_call_enabled
  defp on?(team, :files), do: team.files_enabled
  defp on?(team, :checklists), do: team.checklists_enabled
  defp on?(team, :safety_reports), do: team.safety_reports_enabled

  defp message(%{member_logins: true}, :member_logins),
    do: "Member logins turned on. Members can log in now."

  defp message(_team, :member_logins), do: "Member logins turned off. Members cannot log in."
  defp message(%{chores_enabled: true}, :chores), do: "Chores turned on."
  defp message(_team, :chores), do: "Chores turned off."
  defp message(%{certificates_enabled: true}, :certificates), do: "Certificates turned on."
  defp message(_team, :certificates), do: "Certificates turned off."

  defp message(%{membership_letters_enabled: true}, :membership_letters),
    do: "Membership letters turned on."

  defp message(_team, :membership_letters), do: "Membership letters turned off."
  defp message(%{whiteboard_enabled: true}, :whiteboard), do: "Whiteboard turned on."
  defp message(_team, :whiteboard), do: "Whiteboard turned off."
  defp message(%{travel_enabled: true}, :travel), do: "Travel turned on."
  defp message(_team, :travel), do: "Travel turned off."
  defp message(%{member_photos_enabled: true}, :member_photos), do: "Member photos turned on."
  defp message(_team, :member_photos), do: "Member photos turned off."
  defp message(%{on_call_enabled: true}, :on_call), do: "On call turned on."
  defp message(_team, :on_call), do: "On call turned off."
  defp message(%{files_enabled: true}, :files), do: "Files turned on."
  defp message(_team, :files), do: "Files turned off."
  defp message(%{checklists_enabled: true}, :checklists), do: "Checklists turned on."
  defp message(_team, :checklists), do: "Checklists turned off."

  defp message(%{safety_reports_enabled: true}, :safety_reports),
    do: "Safety reports turned on."

  defp message(_team, :safety_reports), do: "Safety reports turned off."

  defp every_member_card_message(%{every_member_card: false}, _made),
    do: "Every member gets a card turned off. Cards already made stay."

  defp every_member_card_message(_team, 0), do: "Every member gets a card turned on."

  defp every_member_card_message(_team, made) do
    "Every member gets a card turned on. " <>
      Service.Format.count(made, one: "%d card", many: "%d cards") <>
      " created. Emailing them now."
  end

  def render(assigns) do
    ~H"""
    <.team_settings_tabs team={@current_team} current={:features} />
    <div class="measure">
      <p class="lead">Turn on what your team uses.</p>

      <div id="features" class="flex flex-col gap-6">
        <.switch
          id="feature-checklists"
          label="Checklists"
          beta
          checked={@current_team.checklists_enabled}
          phx-click="set"
          phx-value-feature="checklists"
        >
          Checklists for equipment, run on a phone from a sticker on each item. Team admins
          mark problems fixed. Still in beta, so how it works will change.
        </.switch>

        <.switch
          id="feature-files"
          label="Files"
          checked={@current_team.files_enabled}
          phx-click="set"
          phx-value-feature="files"
        >
          Photos and documents on an activity or an equipment item. Any member adds files to
          an activity. Only team admins add files to an equipment item.
        </.switch>

        <.set_by_sar_duty id="feature-id-cards" label="ID cards" on?={@current_team.id_cards_enabled}>
          Members add their ID card to Apple Wallet or Google Wallet. SAR Duty turns ID cards
          on. Email support@sarduty.com to ask.
        </.set_by_sar_duty>

        <div class="flex flex-col gap-6 pl-8">
          <.switch
            id="feature-every-member-card"
            label="Every member gets a card"
            checked={@current_team.every_member_card}
            disabled={!@current_team.id_cards_enabled}
            phx-click="set"
            phx-value-feature="every_member_card"
            {turn_on_cards_confirm(@current_team, @card_plan)}
          >
            Every current member with a photo gets an ID card, emailed to them. Members who
            join or add a photo get theirs at the next refresh.
            <.needs_id_cards :if={!@current_team.id_cards_enabled} />
            <span :if={@without_photo > 0} id="every-member-card-no-photo" class="block">
              {no_photo_text(@without_photo)}
              <.a
                id="every-member-card-no-photo-link"
                navigate={~p"/teams/#{@current_team}/reports/members-without-a-photo"}
              >Members without a photo</.a>
            </span>
            <span :if={@without_email != []} id="every-member-card-no-email" class="block">
              {no_email_text(@without_email, @service)}
            </span>
          </.switch>
        </div>

        <.switch
          id="feature-member-logins"
          label="Member logins"
          checked={@current_team.member_logins}
          phx-click="set"
          phx-value-feature="member_logins"
          {turn_off_confirm(@current_team.member_logins, "Turn off member logins?", "Members cannot log in, and a member's next page says it is not found.", "Turn off member logins")}
        >
          Members log in with the email or mobile number your team has in {@service}. They see
          the Dashboard, the members list, and Your membership, and reply to activities.
          Retired members cannot log in.
        </.switch>

        <div class="flex flex-col gap-6 pl-8">
          <.switch
            id="feature-certificates"
            label="Certificates"
            checked={@current_team.certificates_enabled}
            disabled={!@current_team.member_logins}
            phx-click="set"
            phx-value-feature="certificates"
          >
            Members send a certificate, and a team admin checks it before recording the award.
            <.needs_member_logins :if={!@current_team.member_logins} />
          </.switch>

          <.switch
            id="feature-chores"
            label="Chores"
            checked={@current_team.chores_enabled}
            disabled={!@current_team.member_logins}
            phx-click="set"
            phx-value-feature="chores"
          >
            Members log chores, and team admins accept them for hours.
            <.needs_member_logins :if={!@current_team.member_logins} />
            <.a
              :if={Team.chores?(@current_team)}
              navigate={~p"/teams/#{@current_team}/settings/chore-categories"}
            >Chore categories</.a>
          </.switch>

          <.switch
            id="feature-membership-letters"
            label="Membership letters"
            checked={@current_team.membership_letters_enabled}
            disabled={!@current_team.member_logins or !@current_team.id_cards_enabled}
            phx-click="set"
            phx-value-feature="membership_letters"
          >
            Members get a letter signed by {@current_team.authorized_by_name ||
              "your team's signer"} that says they are a member in good standing. Nobody checks
            each letter first. <.needs_member_logins :if={!@current_team.member_logins} />
            <.needs_id_cards :if={!@current_team.id_cards_enabled} />
          </.switch>
          <.needed_banner
            id="membership-letters-needed"
            what="Membership letters"
            needed={@letter_needs}
            team={@current_team}
          />
        </div>

        <.switch
          id="feature-member-photos"
          label="Member photos"
          checked={@current_team.member_photos_enabled}
          phx-click="set"
          phx-value-feature="member_photos"
        >
          Members add their own photo for their ID card, and a team admin checks it first. Team admins ask a member for one by email.
          <.spinner :if={@checking_photos?} id="photos-checking" class="block">
            Checking who has a photo…
          </.spinner>
          <.photo_asks
            :if={(!@checking_photos? and @photo_asks) && @photo_asks.to_ask != []}
            asks={@photo_asks}
            team={@current_team}
            now={@now}
          />
        </.switch>

        <.switch
          id="feature-on-call"
          label="On call"
          checked={@current_team.on_call_enabled or @reading_on_call?}
          disabled={@reading_on_call?}
          phx-click="set"
          phx-value-feature="on_call"
        >
          Members say when they are off call, and everyone sees who is on call. An away period counts as off call. {if @current_team.d4h_on_call,
            do: "SAR Duty sends both to #{@service}.",
            else: "Other apps do not see it."}
          <.spinner
            :if={@reading_on_call? and SetTeamFeature.reads_on_call?(@current_team)}
            id="on-call-reading"
            class="block"
          >
            Reading off call times from {@service}…
          </.spinner>
        </.switch>

        <.switch
          id="feature-safety-reports"
          label="Safety reports"
          checked={@current_team.safety_reports_enabled}
          phx-click="set"
          phx-value-feature="safety_reports"
        >
          Members report injuries, illness, damage, and near misses. Team admins answer your organization's questions and accept each report into {@service}. Members write them while member logins are on.
          <.spinner :if={@reading_safety_reports?} id="safety-reports-reading" class="block">
            Reading safety reports from {@service}…
          </.spinner>
          <span
            :if={
              @current_team.safety_reports_enabled and !@current_team.d4h_safety_reports and
                !@reading_safety_reports?
            }
            id="safety-reports-off-in-d4h"
            class="block font-semibold"
          >
            {@service} has Health and Safety turned off for your team. Turn it on in {@service}.
          </span>
        </.switch>

        <.set_by_sar_duty
          :if={@current_team.forms_enabled}
          id="feature-team-forms"
          label="Team forms"
          on?={true}
        >
          Your own forms, filled in from an activity. Only your team sees them. SAR Duty
          turned them on. <.a navigate={~p"/teams/#{@current_team}/settings/forms"}>Forms</.a>
        </.set_by_sar_duty>

        <.switch
          id="feature-travel"
          label="Travel"
          checked={@current_team.travel_enabled}
          phx-click="set"
          phx-value-feature="travel"
        >
          How members got to each incident, and the km round trip from home, on the
          incident's Travel tab. Members confirm theirs before you publish.
        </.switch>

        <.switch
          id="feature-whiteboard"
          label="Whiteboard"
          checked={@current_team.whiteboard_enabled}
          phx-click="set"
          phx-value-feature="whiteboard"
        >
          Your {@service} whiteboard, on the Dashboard and its own page.
          <.spinner :if={@reading_whiteboard?} id="whiteboard-reading" class="block">
            Reading the whiteboard from {@service}…
          </.spinner>
          <span
            :if={
              @current_team.whiteboard_enabled and !@current_team.d4h_whiteboard and
                !@reading_whiteboard?
            }
            id="whiteboard-off-in-d4h"
            class="block font-semibold"
          >
            {@service} has the whiteboard turned off for your team. Turn it on in {@service}.
          </span>
        </.switch>
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :on?, :boolean, required: true
  slot :inner_block, required: true

  # A feature SAR Duty turns on: where a switch would be, whether it is on.
  defp set_by_sar_duty(assigns) do
    ~H"""
    <div id={@id} class="switch-row">
      <div class="grow">
        <span class="block font-semibold">{@label}</span>
        <span class="hint block">{render_slot(@inner_block)}</span>
      </div>
      <.badge kind={if @on?, do: :success, else: :default}>{if @on?, do: "On", else: "Off"}</.badge>
    </div>
    """
  end

  attr :asks, :map, required: true, doc: "AskForPhoto.load_missing/2's"
  attr :team, :map, required: true
  attr :now, :any, required: true

  defp photo_asks(assigns) do
    ~H"""
    <span id="photo-asks" class="block">
      {PhotoAsk.missing_text(@asks, @now, @team.timezone)}
      <.a
        :if={BuiltIn.runs?(BuiltIn.get("members-without-a-photo"), @team)}
        id="photo-asks-report"
        navigate={~p"/teams/#{@team}/reports/members-without-a-photo"}
      >Members without a photo</.a>
    </span>
    <span class="mt-2 block">
      <.button
        id="ask-photos"
        size={:sm}
        phx-click="ask-photos"
        phx-disable-with="Asking…"
        {PhotoAsk.missing_confirm(@asks, @now, @team.timezone)}
      >
        {PhotoAsk.missing_button(@asks)}
      </.button>
    </span>
    """
  end

  defp needs_member_logins(assigns) do
    ~H"""
    <span class="block">Turn on member logins first.</span>
    """
  end

  defp needs_id_cards(assigns) do
    ~H"""
    <span class="block">Works once ID cards are on.</span>
    """
  end

  # Turning on makes and emails a card for each member, so it asks first, with the
  # counts, and from 10 emails up waits on a check box (send_confirm/3). Turning off
  # cancels none, so it doesn't.
  defp turn_on_cards_confirm(%Team{every_member_card: false}, %{cards: cards} = plan)
       when cards > 0 do
    plan.emails
    |> send_confirm("Turn on Every member gets a card?", cards_confirm(plan))
    |> Map.put(
      "data-confirm-button",
      Service.Format.count(cards, one: "Create %d card", many: "Create %d cards")
    )
  end

  defp turn_on_cards_confirm(_team, _plan), do: %{}

  # "Creates 40 cards and emails 38 members.", then "2 have no email." when some do.
  defp cards_confirm(%{cards: cards, emails: emails, no_email: no_email}) do
    created = "Creates #{Service.Format.count(cards, one: "%d card", many: "%d cards")}"

    emailed =
      if emails > 0,
        do: " and emails #{Service.Format.count(emails, one: "%d member", many: "%d members")}.",
        else: "."

    without =
      no_email > 0 &&
        Service.Format.count(no_email, one: "%d has no email.", many: "%d have no email.")

    Enum.filter([created <> emailed, without], & &1)
  end

  # "3 members have no photo, so they get no card yet." Hidden at 0 (#1012).
  defp no_photo_text(count) do
    Service.Format.count(count, one: "%d member has", many: "%d members have") <>
      " no photo, so they get no card yet."
  end

  defp no_email_text(members, service) do
    count =
      members |> length() |> Service.Format.count(one: "%d member has", many: "%d members have")

    names = members |> Enum.map(& &1.name) |> Service.Format.and_list()
    "#{count} no email in #{service}, so they get a card but no email: #{names}."
  end

  # Turning off logs members out, so it asks first. Turning on doesn't.
  defp turn_off_confirm(false, _question, _body, _button), do: %{}

  defp turn_off_confirm(true, question, body, button),
    do: %{"data-confirm" => "#{question} #{body}", "data-confirm-button" => button}
end
