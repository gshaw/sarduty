defmodule Web.MeLive do
  use Web, {:live_view_app_layout, access: :member, view_events: ["year"]}

  import Web.Components.Chart, only: [stat: 1]
  import Web.Components.Equipment, only: [held_table: 1]
  import Web.Components.MeYear
  import Web.Components.MemberLetter
  import Web.Components.MilestoneList
  import Web.Components.PersonHead

  alias App.Model.Activity
  alias App.Model.Certificate
  alias App.Model.Chore
  alias App.Model.CustomField
  alias App.Model.EquipmentItem
  alias App.Model.MemberCard
  alias App.Model.MemberPhoto
  alias App.Model.MembershipLetter
  alias App.Model.Milestone
  alias App.Model.Standing
  alias App.Model.TaxCreditLetter
  alias App.Model.Team
  alias App.Operation.AskForPhoto
  alias App.Operation.SaveCertificate
  alias App.ViewData.EquipmentList
  alias App.ViewData.MemberChores
  alias App.ViewData.MemberRecords
  alias App.ViewData.MemberYear
  alias Service.Format
  alias Web.CertificateText
  alias Web.Components.MemberSidebar
  alias Web.QualificationText

  # Your membership (#406), /teams/:subdomain/me: a member's own page on one team. One
  # year of their activities (#576), this year unless `?year=` picks another, with its
  # hours as the tax credit letter counts them, and their qualifications and the
  # equipment they hold in the main column; their ID card,
  # membership letter, latest tax credit letter, contact details, and milestones in a sidebar, split by space, not
  # boxes (/styles/card).
  # `current_member` comes from the login (Web.UserAuth, :ensure_team_access), never from
  # the URL.
  def mount(_params, _session, socket) do
    member = socket.assigns.current_member
    team = member.team
    now = DateTime.utc_now()
    attended = MemberRecords.attended(member, now)

    socket =
      socket
      |> assign(:page_title, member.name)
      |> assign(member: member, team: team, now: now, organization_name: organization_name(team))
      |> assign(:today, now |> DateTime.shift_zone!(team.timezone) |> DateTime.to_date())
      |> assign(:standing, Standing.today(member, team, now))
      |> assign_years(attended)
      |> assign(:chores, chore_stats(member, now))
      |> assign(:qualifications, MemberRecords.qualifications(member, now))
      |> assign(:certificates, sent_certificates(member))
      |> assign(:equipment, team |> EquipmentItem.held_by(member) |> EquipmentList.held_rows())
      |> assign_sidebar()

    {:ok, socket}
  end

  defp assign_sidebar(socket) do
    %{member: member, team: team, now: now} = socket.assigns

    assign(socket,
      card: team.id_cards_enabled && MemberCard.find_current(team, member),
      photo: own_photo(team, member, now),
      letter: member |> TaxCreditLetter.get_all_for_member() |> List.first(),
      fields?: CustomField.member_fields(team.id, :self) != [],
      milestones: Milestone.for_member(member, now)
    )
  end

  # Where the member's own photo stands, on a team with Member photos on (#1029): the
  # one they added that waits, the last one declined, with its message, and a team
  # admin's ask. Nil with Member photos off.
  defp own_photo(team, member, now) do
    if Team.member_photos?(team) do
      declined = MemberPhoto.declined_for_member(member)

      %{
        waiting: MemberPhoto.waiting_for_member(member),
        declined: declined,
        declined_message: declined && Web.MemberPhoto.decline_message(declined, team, now),
        ask: AskForPhoto.open_for(team, member, now)
      }
    end
  end

  defp organization_name(team), do: Team.organization_name(team) || "Your organization"

  # When they last attended, for the header, and the years the menu offers.
  defp assign_years(socket, attended) do
    %{member: member, team: team, now: now} = socket.assigns

    assign(socket,
      any_activities?: attended != [],
      last_attended_at: attended |> List.first() |> then(&(&1 && &1.started_at)),
      years: MemberRecords.years_on_team(member, now),
      this_year: Service.YearRange.year_in(now, team.timezone)
    )
  end

  # The year's 10 latest, its activity count for the year page's link, and its hours.
  def handle_params(params, _uri, socket) do
    %{member: member, team: team, years: years, now: now} = socket.assigns
    year = year!(params["year"], years)
    rows = MemberRecords.attendances(member, year, now)

    {:noreply,
     assign(socket,
       year: year,
       activities: Enum.take(rows, 10),
       activity_count: MemberYear.activities(rows),
       hours: MemberYear.hours(rows, year, team.timezone, Activity.hours_tags(team))
     )}
  end

  # The member's waiting and declined certificates (#493), on a team with certificates
  # on. Nil hides Add certificate.
  defp sent_certificates(member),
    do: if(Team.certificates?(member.team), do: Certificate.get_open_for_member(member))

  # A line about the member's chores this year (#341), on a team with chores on; the
  # chores themselves are on Chores, one page for everyone (#645). Nil hides the section.
  defp chore_stats(member, now) do
    if Team.chores?(member.team) do
      year = Service.YearRange.year_in(now, member.team.timezone)
      chores = Chore.get_all_for_member(member)
      %{any?: chores != [], year: year, stats: MemberChores.stats(chores, year)}
    end
  end

  def render(assigns) do
    ~H"""
    <%!-- Away shows as a reminder; a retired member can't log in. --%>
    <.person_head
      id="member-head"
      name={@member.name}
      photo={Web.MemberPhoto.path(@team, @member)}
      standing={@standing}
      facts={facts(@member, @last_attended_at, @team.timezone)}
    />

    <div class="membership mt-6">
      <div class="min-w-0">
        <.activities
          team={@team}
          year={@year}
          this_year={@this_year}
          years={@years}
          activities={@activities}
          activity_count={@activity_count}
          any_activities?={@any_activities?}
          hours={@hours}
        />
        <.chores :if={@chores} team={@team} chores={@chores} />
        <.qualifications
          team={@team}
          organization_name={@organization_name}
          now={@now}
          qualifications={@qualifications}
          certificates={@certificates}
          primary={!@chores}
        />
        <.equipment :if={@equipment != []} team={@team} rows={@equipment} />
      </div>
      <aside class="membership-aside">
        <div :if={@team.id_cards_enabled || @letter || @photo} class="membership-aside-top">
          <.id_card
            :if={@team.id_cards_enabled || @photo}
            team={@team}
            member={@member}
            card={@card}
            photo={@photo}
          />
          <.membership_letter
            :if={MembershipLetter.allowed?(@team, @standing, :member)}
            team={@team}
          />
          <.member_letter
            :if={@letter}
            id="letter"
            team={@team}
            letter={@letter}
            year={@letter.year}
            hours={false}
          />
        </div>
        <div class="membership-aside-bottom">
          <.contact_details
            team={@team}
            member={@member}
            fields?={@fields?}
          />
          <.milestones milestones={@milestones} today={@today} />
        </div>
      </aside>
    </div>
    """
  end

  attr :team, :map, required: true
  attr :year, :integer, required: true
  attr :this_year, :integer, required: true
  attr :years, :list, required: true
  attr :activities, :list, required: true
  attr :activity_count, :integer, required: true
  attr :any_activities?, :boolean, required: true
  attr :hours, :map, required: true

  # Total first: it's the number people check. Primary and secondary are the letter's.
  defp activities(assigns) do
    ~H"""
    <section id="activities">
      <h2 class="heading">Activities</h2>
      <.year_menu years={@years} year={@year} />
      <div :if={@activities != []} id="year-stats" class="chart-stats">
        <.stat id="stat-total" value={Format.hours(@hours.total_minutes)} label="Total hours" />
        <.stat
          id="stat-primary"
          value={Format.hours(@hours.primary_minutes)}
          label="Primary hours"
        />
        <.stat
          id="stat-secondary"
          value={Format.hours(@hours.secondary_minutes)}
          label="Secondary hours"
        />
      </div>
      <.empty_state :if={!@any_activities?} id="no-activities" title="No activities yet">
        Activities you attend show here after SAR Duty refreshes.
        <:action>
          <p class="action">
            <.a id="coming-up-link" navigate={~p"/teams/#{@team}/activities?when=upcoming"}>Activities coming up</.a>
          </p>
        </:action>
      </.empty_state>
      <.empty_state
        :if={@any_activities? and @activities == []}
        id="no-activities-in-year"
        title={"No activities in #{@year}"}
      >
        {if @year == @this_year,
          do: "Activities you attend show here after SAR Duty refreshes.",
          else: "Pick another year to see its activities."}
      </.empty_state>
      <.row_count count={length(@activities)} noun="activities" id="activities-count" />
      <.table
        :if={@activities != []}
        id="activities-list"
        rows={@activities}
        row_id={&"activities-list-#{&1.id}"}
      >
        <:col :let={attendance} label="Date" class="w-px whitespace-nowrap">
          <.date_cell value={attendance.started_at} timezone={@team.timezone} />
        </:col>
        <:col :let={attendance} label="Activity">
          <.activity_cell activity={attendance.activity} team={@team} kind={false} />
        </:col>
        <:col :let={attendance} label="Kind" class="w-px whitespace-nowrap max-md:hidden">
          <.activity_kind_mark activity={attendance.activity} />
        </:col>
        <:col :let={attendance} label="Hours" align="right" class="w-px whitespace-nowrap">
          <.hours_cell minutes={MemberRecords.minutes(attendance)} />
        </:col>
      </.table>
      <p :if={@activities != []} class="action mt-2">
        <.a
          id="all-activities"
          navigate={~p"/teams/#{@team}/me/activities?year=#{@year}"}
        >All {Format.count(@activity_count, one: "1 activity", many: "%d activities")} in {@year}</.a>
      </p>
    </section>
    """
  end

  attr :team, :map, required: true
  attr :chores, :map, required: true

  defp chores(assigns) do
    ~H"""
    <section id="chores" class="mt-8">
      <h2 class="heading">Chores</h2>
      <p :if={!@chores.any?} id="no-chores">
        Log a chore after you do one, such as fixing equipment or admin. It counts once a team admin accepts it.
      </p>
      <p :if={@chores.any?} id="chores-summary">{chores_summary(@chores)}</p>
      <.page_actions id="chores-actions" primary>
        <:action id="chore-log" navigate={~p"/teams/#{@team}/chores/new"}>Log chore</:action>
        <:action
          :if={@chores.any?}
          id="all-chores"
          navigate={Web.ChoreCollectionLive.view_path(@team, :yours)}
        >
          Your chores
        </:action>
      </.page_actions>
    </section>
    """
  end

  defp chores_summary(%{year: year, stats: stats}) do
    accepted = "#{Format.duration(stats.accepted_minutes)} accepted in #{year}"

    if stats.waiting_minutes > 0,
      do: "#{accepted}, #{Format.duration(stats.waiting_minutes)} waiting for a team admin.",
      else: "#{accepted}."
  end

  attr :team, :map, required: true
  attr :now, :any, required: true
  attr :qualifications, :list, required: true
  attr :certificates, :list, default: nil
  attr :organization_name, :string, required: true
  attr :primary, :boolean, required: true, doc: "with no chores above, Add certificate is blue"

  # Certificates the member sent (#493) sit at the top of the one table, so it reads the
  # same on a team on SAR Duty Records.
  defp qualifications(assigns) do
    assigns =
      assign(
        assigns,
        :rows,
        Enum.map(assigns.certificates || [], &%{certificate: &1}) ++ assigns.qualifications
      )

    ~H"""
    <section id="qualifications" class="mt-8">
      <h2 class="heading">Qualifications</h2>
      <.page_actions id="qualifications-actions" primary={@primary}>
        <:action
          :if={@certificates}
          id="certificate-add"
          navigate={~p"/teams/#{@team}/certificates/new"}
        >
          Add certificate
        </:action>
      </.page_actions>
      <.empty_state :if={@rows == []} id="no-qualifications" title="No qualifications yet">
        Qualifications your team records show here.
      </.empty_state>
      <.row_count count={length(@rows)} noun="qualifications" id="qualifications-count" />
      <.table
        :if={@rows != []}
        id="qualifications-list"
        rows={@rows}
        row_id={&row_id/1}
        row_class={&row_class/1}
      >
        <:col :let={row} label="Qualification">
          <.sent_certificate :if={row[:certificate]} team={@team} certificate={row.certificate} />
          <%= if row[:award] do %>
            <.qualification_cell qualification={row.award.qualification} team={@team} link={false} />
            <span :if={row.award.qualification.organization_owned} class="hint">
              · {@organization_name}
            </span>
            <span :if={row.award.d4h_document_id} class="hint block">
              <.a
                id={"certificate-#{row.award.id}"}
                href={~p"/teams/#{@team}/me/qualifications/#{row.award.id}/certificate"}
              >Certificate</.a>
            </span>
          <% end %>
        </:col>
        <:col :let={row} label="Expires" class="w-px whitespace-nowrap">
          <%= if certificate = row[:certificate] do %>
            <.date_cell value={certificate.ends_on} timezone={@team.timezone} />
            <.badge :if={certificate.status == :waiting}>Waiting</.badge>
            <.badge :if={certificate.status == :declined} kind={:warning}>Declined</.badge>
          <% else %>
            <.expires_cell value={row.award.ends_at} now={@now} timezone={@team.timezone} />
          <% end %>
        </:col>
      </.table>
    </section>
    """
  end

  defp row_id(%{certificate: certificate}),
    do: "qualifications-list-certificate-#{certificate.id}"

  defp row_id(row), do: "qualifications-list-#{row.award.qualification_id}"

  defp row_class(%{certificate: _certificate}), do: nil
  defp row_class(row), do: QualificationText.row_class(row)

  attr :team, :map, required: true
  attr :certificate, :map, required: true

  # Waiting: changed from its link until it goes to D4H. Declined: why, until deleted.
  defp sent_certificate(assigns) do
    ~H"""
    <%= if @certificate.status == :waiting and Certificate.member_can_change?(@certificate) do %>
      <.a
        id={"certificate-edit-#{@certificate.id}"}
        navigate={~p"/teams/#{@team}/certificates/#{@certificate.id}/edit"}
      >{CertificateText.title(@certificate)}</.a>
    <% else %>
      {CertificateText.title(@certificate)}
    <% end %>
    <span :if={@certificate.status == :waiting} class="hint block">
      Sent {Format.date_short(@certificate.inserted_at, @team.timezone)}. {if @certificate.qualification_id,
        do: "A team admin looks at it next.",
        else: "A team admin selects the qualification next."}
    </span>
    <span :if={@certificate.status == :declined} class="hint block">
      {@certificate.decline_reason}
    </span>
    <.a
      :if={@certificate.status == :declined}
      id={"certificate-delete-#{@certificate.id}"}
      href="#"
      phx-click="delete-certificate"
      phx-value-id={@certificate.id}
      data-confirm={CertificateText.delete_question(@certificate)}
    >Delete</.a>
    """
  end

  attr :team, :map, required: true
  attr :member, :map, required: true
  attr :card, :any, default: nil, doc: "the member's card, nil for none, false with ID cards off"
  attr :photo, :map, default: nil, doc: "from own_photo/3, nil with Member photos off"

  # The member's ID card, and the photo on it (#1029): theirs to change, with a team
  # admin's check. No Photos page: the photo lives where the card does. With ID cards
  # off the photo is still theirs to change, since the team's records hold it too.
  defp id_card(assigns) do
    assigns = assign(assigns, :change_photo, change_photo_text(assigns.member, assigns.photo))

    ~H"""
    <div id="id-card">
      <h2 class="chart-title mb-1">{if @team.id_cards_enabled, do: "ID card", else: "Photo"}</h2>
      <p :if={@card} class="hint mb-2">
        Your ID card shows you are a current member of {@team.name}, with your endorsements.
        Show it at the door, or to another agency at an incident.
      </p>
      <p :if={@card == nil} id="no-card" class={["hint", if(@photo, do: "mb-2", else: "mb-0")]}>
        No ID card yet. Your team admins issue them. Ask one for yours.
      </p>
      <.own_photo :if={@photo} photo={@photo} team={@team} member={@member} />
      <%!-- The card's page has the card, both Wallets, Save image, Print, and Verify (#973). --%>
      <ul :if={@card || @photo} id="card-actions" class="action-list">
        <li :if={@card}><.a id="show-id-card" href={Web.CardLinks.path(@card)}>Show ID card</.a></li>
        <li :if={@photo}>
          <.a id="change-photo" navigate={Web.MePhotoLive.path(@team)}>{@change_photo}</.a>
        </li>
      </ul>
    </div>
    """
  end

  attr :team, :map, required: true

  # Each day's is a new one (#1260), so there is no list of them here.
  defp membership_letter(assigns) do
    ~H"""
    <div id="membership-letter">
      <h2 class="chart-title mb-1">Membership letter</h2>
      <p class="hint mb-2">
        Says you are a member in good standing of {@team.name}. Anyone you give it to can
        verify it.
      </p>
      <ul class="action-list">
        <li>
          <.a
            id="get-membership-letter"
            href={~p"/teams/#{@team}/me/membership-letter"}
            method="post"
            download
          >Get membership letter</.a>
        </li>
      </ul>
    </div>
    """
  end

  defp change_photo_text(_member, nil), do: nil

  defp change_photo_text(member, photo),
    do: if(member.has_photo or photo.waiting, do: "Change photo", else: "Add a photo")

  attr :photo, :map, required: true
  attr :team, :map, required: true
  attr :member, :map, required: true

  # What the member needs to know about their photo, and nothing while all is well: one
  # that waits, a decline, a team admin's ask, or no photo yet.
  defp own_photo(assigns) do
    ~H"""
    <div :if={@photo.waiting} id="own-photo-waiting" class="media mb-3">
      <div class="photo-card photo-card-small">
        <img
          id="own-photo-waiting-image"
          src={Web.MemberPhoto.waiting_path(@team, @photo.waiting, :placed)}
          alt="Your new photo"
        />
      </div>
      <div>
        <span class="block">Your new photo is waiting for a team admin.</span>
        <span class="hint block">
          {if @team.id_cards_enabled,
            do: "Your ID card shows it once they accept it.",
            else: "It becomes your photo once they accept it."}
        </span>
      </div>
    </div>
    <.warning_text :if={@photo.declined && !@photo.waiting} id="own-photo-declined" class="mb-3">
      Your last photo was declined.
      <span :if={@photo.declined_message} id="own-photo-declined-message" class="block">
        {@photo.declined_message}
      </span>
    </.warning_text>
    <p
      :if={@photo.ask && !@photo.ask.ask.declined && !@photo.waiting}
      id="own-photo-asked"
      class="mb-3"
    >
      {@photo.ask.asked_by} asked for a photo.
    </p>
    <p
      :if={!@member.has_photo && !@photo.waiting && !@photo.declined && !@photo.ask}
      id="own-photo-none"
      class="hint mb-2"
    >
      You have no photo yet.{if @team.id_cards_enabled, do: " An ID card needs one."}
    </p>
    """
  end

  attr :team, :map, required: true
  attr :member, :map, required: true
  attr :fields?, :boolean, required: true, doc: "the team has member fields a member sees"

  # Each part has its own Change page; email is the team admins' to change, in D4H.
  defp contact_details(assigns) do
    ~H"""
    <div id="contact-details">
      <h2 class="chart-title mb-1">Contact details</h2>
      <dl>
        <dt>Mobile</dt>
        <dd id="contact-mobile">{Service.Phone.format(@member.phone) || "None"}</dd>
        <dt>Email</dt>
        <dd id="contact-email">
          {@member.email || "None"}
          <span class="hint block">Ask a team admin to change it.</span>
        </dd>
        <dt>Address</dt>
        <dd id="contact-address">{@member.address || "None"}</dd>
        <.emergency_contact
          id="contact-emergency"
          label="Emergency contact"
          contact={@member.primary_emergency_contact}
        />
        <.emergency_contact
          :if={MemberSidebar.shown?(@member.secondary_emergency_contact)}
          id="contact-emergency-2"
          label="Second emergency contact"
          contact={@member.secondary_emergency_contact}
        />
      </dl>
      <ul id="contact-actions" class="action-list">
        <li>
          <.a id="change-mobile" navigate={~p"/teams/#{@team}/me/mobile"}>Change mobile number</.a>
        </li>
        <li>
          <.a id="change-address" navigate={~p"/teams/#{@team}/me/address"}>Change mailing address</.a>
        </li>
        <li>
          <.a
            id="change-contacts"
            navigate={~p"/teams/#{@team}/me/emergency-contacts"}
          >Change emergency contacts</.a>
        </li>
        <li :if={@fields?}>
          <.a id="change-fields" navigate={~p"/teams/#{@team}/me/fields"}>Change fields</.a>
        </li>
      </ul>
    </div>
    """
  end

  attr :team, :map, required: true
  attr :rows, :list, required: true

  # Everything they hold, so they know what to bring back (#490), as a team admin sees it
  # on their Equipment tab.
  defp equipment(assigns) do
    ~H"""
    <section id="equipment" class="mt-8">
      <h2 class="heading">Equipment</h2>
      <.held_table id="equipment-list" rows={@rows} team={@team} />
    </section>
    """
  end

  attr :milestones, :list, required: true
  attr :today, Date, required: true

  defp milestones(assigns) do
    ~H"""
    <div id="milestones">
      <h2 class="chart-title mb-1">Milestones</h2>
      <p :if={@milestones == []} id="no-milestones" class="hint mb-0">
        No milestones yet. The first comes with your first incident, 100 hours, or 1 year on
        the team.
      </p>
      <.row_count count={length(@milestones)} noun="milestones" id="milestones-count" />
      <.milestone_list
        :if={@milestones != []}
        id="milestones-list"
        milestones={@milestones}
        today={@today}
      />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :contact, :map, default: nil

  # As a team admin sees it on the member's page: the name, then each phone on its own
  # line.
  defp emergency_contact(assigns) do
    ~H"""
    <dt>{@label}</dt>
    <dd id={@id}>
      <%= if MemberSidebar.shown?(@contact) do %>
        {MemberSidebar.contact_name(@contact)}
        <span :for={phone <- MemberSidebar.phones(@contact)} class="block">
          {Service.Phone.format(phone)}
        </span>
      <% else %>
        None
      <% end %>
    </dd>
    """
  end

  def handle_event("year", %{"year" => year}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/teams/#{socket.assigns.team}/me?year=#{year}")}

  def handle_event("delete-certificate", %{"id" => id}, socket) do
    member = socket.assigns.member
    certificate = Certificate.find_for_member!(member, id)

    socket =
      case SaveCertificate.delete_own(member, certificate) do
        :ok -> put_flash(socket, :info, "Deleted your certificate.")
        {:error, :decided} -> put_flash(socket, :error, "This certificate cannot be deleted now.")
      end

    {:noreply, assign(socket, :certificates, sent_certificates(member))}
  end
end
