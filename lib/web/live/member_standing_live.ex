defmodule Web.MemberStandingLive do
  use Web, :live_view_app_layout

  import Web.Components.MemberPage

  alias App.Adapter.D4H
  alias App.Model.EquipmentItem
  alias App.Model.Group
  alias App.Model.GroupMember
  alias App.Model.Member
  alias App.Model.MemberAwayPeriod
  alias App.Model.MemberCheckIn
  alias App.Model.Milestone
  alias App.Model.NoShow
  alias App.Model.Standing
  alias App.Operation.DeleteAwayPeriod
  alias App.Operation.DeleteCheckIn
  alias App.Operation.EndAwayPeriod
  alias App.Operation.SetGroupMember
  alias App.Operation.SetMemberNotAPerson
  alias App.Operation.SetMemberRetired
  alias App.Repo
  alias Web.Components.MemberSidebar

  # A member's standing (#366), and the one place a team admin changes it (#1053): Active,
  # away for a dated period, retiring, retired, or not a person, and the team's check-ins
  # with them. Away periods, check-ins, and Not a person are SAR Duty's own, never sent.
  # Retiring is the team's Retiring group (#514), so marking a member retiring adds them
  # to it, through SetGroupMember like the Groups tab. Mark as retired and Mark as
  # rejoined are D4H's retire and unretire. Adding an away period or a check-in is its own
  # page (Web.MemberStandingFormLive), so the tab reads as the member's standing. Members
  # don't see this page.
  def mount(_params, _session, socket) do
    {:ok, socket}
  end

  def handle_params(params, _uri, socket) do
    member = socket.assigns.current_team |> Member.find!(params["id"]) |> Repo.preload(:team)

    {:noreply,
     socket
     |> assign(:page_title, "#{member.name} · Standing")
     |> assign(:member, member)
     |> assign(:last_attended_at, Member.last_attended_at(member))
     |> assign(:equipment, EquipmentItem.held_by(member.team, member))
     |> assign(:attended?, Member.attended?(member))
     |> assign(:fields?, MemberSidebar.fields?(member, true))
     |> assign(:photo_waiting?, MemberSidebar.photo_waiting?(member, true))
     |> load_standing()}
  end

  def handle_event("delete-check-in", %{"id" => id}, socket) do
    message =
      case DeleteCheckIn.call(socket.assigns.current_team, id) do
        {:ok, _check_in} -> "Check-in deleted."
        :gone -> "That check-in was deleted already."
      end

    {:noreply, socket |> put_flash(:info, message) |> load_standing()}
  end

  def handle_event("end-away", %{"id" => id}, socket) do
    %{current_team: team, current_user: user} = socket.assigns

    case EndAwayPeriod.call(team, id, user) do
      {:ok, _period} ->
        {:noreply, socket |> put_flash(:info, "Away period ended.") |> load_standing()}

      :error ->
        {:noreply, put_flash(socket, :error, "Only a current away period can end early.")}

      :gone ->
        {:noreply,
         socket |> put_flash(:info, "That away period was deleted already.") |> load_standing()}
    end
  end

  def handle_event("delete-away", %{"id" => id}, socket) do
    %{current_team: team, current_user: user} = socket.assigns

    message =
      case DeleteAwayPeriod.call(team, id, user) do
        {:ok, _period} -> "Away period deleted."
        :gone -> "That away period was deleted already."
      end

    {:noreply, socket |> put_flash(:info, message) |> load_standing()}
  end

  def handle_event("mark-retiring", _params, socket) do
    %{current_team: team, current_user: user, member: member} = socket.assigns

    team
    |> SetGroupMember.add(member, socket.assigns.retiring_group, user, DateTime.utc_now())
    |> marked_retiring(socket, "retiring")
  end

  def handle_event("unmark-retiring", _params, socket) do
    %{current_team: team, current_user: user, member: member, retiring_group: group} =
      socket.assigns

    result =
      case GroupMember.get_by(group_id: group.id, member_id: member.id) do
        # Gone already, say from another tab.
        nil -> :ok
        group_member -> SetGroupMember.remove(team, group_member, user, DateTime.utc_now())
      end

    marked_retiring(result, socket, "not retiring")
  end

  # D4H's retire and unretire, on every team (#1053). SetMemberRetired refuses a member
  # who holds items, in words D4H's own refusal leaves out.
  def handle_event(event, _params, socket) when event in ["mark-retired", "mark-rejoined"] do
    %{current_team: team, current_user: user, member: member} = socket.assigns
    retired? = event == "mark-retired"

    case SetMemberRetired.call(team, member, retired?, user, DateTime.utc_now()) do
      {:ok, saved, away_period, problem} ->
        text = if retired?, do: "retired", else: "rejoined"

        {:noreply,
         socket
         |> assign(:member, %{saved | team: member.team})
         |> clear_flash()
         |> put_flash(:info, "Marked #{member.name} as #{text}.#{added_text(away_period)}")
         |> put_problem(problem)
         |> load_standing()}

      {:error, text} ->
        {:noreply, socket |> load_standing() |> put_flash(:error, text)}
    end
  end

  def handle_event(event, _params, socket) when event in ["mark-not-a-person", "mark-person"] do
    %{current_team: team, current_user: user, member: member} = socket.assigns
    not_a_person = event == "mark-not-a-person"

    {:ok, saved} = SetMemberNotAPerson.call(team, member.id, user, not_a_person)
    text = if not_a_person, do: "not a person", else: "a person"

    {:noreply,
     socket
     |> assign(:member, %{member | not_a_person: saved.not_a_person})
     |> put_flash(:info, "Marked #{member.name} as #{text}.")
     |> load_standing()}
  end

  defp put_problem(socket, nil), do: socket
  defp put_problem(socket, problem), do: put_flash(socket, :error, problem)

  defp marked_retiring(:ok, socket, text) do
    message = "Marked #{socket.assigns.member.name} as #{text}."
    {:noreply, socket |> clear_flash() |> put_flash(:info, message) |> load_standing()}
  end

  defp marked_retiring({:error, text}, socket, _text),
    do: {:noreply, socket |> load_standing() |> put_flash(:error, text)}

  defp load_standing(socket) do
    member = socket.assigns.member
    team = member.team
    now = DateTime.utc_now()
    today = Service.Period.today(now, team.timezone)
    periods = MemberAwayPeriod.for_member(member)
    retiring? = team |> Standing.retiring_ids() |> MapSet.member?(member.id)
    year = Service.YearRange.year_in(now, team.timezone)

    assign(socket,
      today: today,
      year: year,
      no_shows: NoShow.for_member(member, year, team.timezone),
      periods: periods,
      check_ins: MemberCheckIn.for_member(member),
      standing: Standing.of(member, periods, retiring?, today, now),
      log_chore?: MemberSidebar.log_chore?(socket.assigns, member),
      looks_like_bot?:
        not member.not_a_person and
          Member.looks_like_not_a_person?(member, socket.assigns.attended?),
      retiring_group:
        team.retiring_d4h_group_id &&
          Group.get_by(team_id: team.id, d4h_group_id: team.retiring_d4h_group_id),
      # An away period moves the years on the team, so they load with it.
      milestones: Milestone.for_member(member, now)
    )
  end

  def render(assigns) do
    ~H"""
    <.member_page
      current_user={@current_user}
      current_member={@current_member}
      member={@member}
      tab={:standing}
      last_attended_at={@last_attended_at}
      standing={@standing}
      milestones={@milestones}
      equipment={@equipment}
      fields?={@fields?}
      maps_app={@current_user.maps_app}
      team_admin?={@team_admin?}
      photo_waiting?={@photo_waiting?}
      log_chore?={@log_chore?}
    >
      <.change_standing
        :if={change_standing_first?(@standing)}
        member={@member}
        standing={@standing}
        equipment={@equipment}
        service={@service}
        retiring_group={@retiring_group}
        looks_like_bot?={@looks_like_bot?}
      />

      <section :if={not bot?(@standing) or @periods != []} id="away-periods" class="not-first:mt-8">
        <h2 class="heading">Away periods</h2>
        <p :if={Standing.adds_time?(@standing)} class="hint">
          Days not to expect {@member.name} at anything, such as during parental leave. Their
          attendance clock starts again when they are back, and they never see the reason.
        </p>
        <.page_actions id="away-periods-actions" primary>
          <:action
            :if={Standing.adds_time?(@standing)}
            id="add-away"
            navigate={~p"/teams/#{@current_team}/members/#{@member.id}/standing/away/new"}
          >
            Add away period
          </:action>
        </.page_actions>
        <.row_count count={length(@periods)} noun="away periods" id="away-periods-count" />
        <.table
          :if={@periods != []}
          id="away-period-list"
          rows={@periods}
          row_id={&"away-period-#{&1.id}"}
          class="table-striped"
        >
          <:col :let={period} label="Reason">
            {period.reason}
          </:col>
          <:col :let={period} label="First day" class="w-px whitespace-nowrap">
            <.date_cell value={period.starts_on} timezone={@member.team.timezone} />
          </:col>
          <:col :let={period} label="Last day" class="w-px whitespace-nowrap">
            <.date_cell value={period.ends_on} timezone={@member.team.timezone} />
          </:col>
          <:col :let={period} label="" class="w-px whitespace-nowrap">
            <.button
              :if={MemberAwayPeriod.early_end(period, @today) != :error}
              id={"end-away-#{period.id}"}
              size={:sm}
              phx-click="end-away"
              phx-value-id={period.id}
              data-confirm={"End the #{period_name(period)} today? #{@member.name} is active from today."}
            >
              End away period
            </.button>
            <.button
              id={"delete-away-#{period.id}"}
              size={:sm}
              variant={:danger}
              phx-click="delete-away"
              phx-value-id={period.id}
              data-confirm={"Delete the #{period_name(period)}? It comes out of #{@member.name}'s standing."}
            >
              Delete
            </.button>
          </:col>
        </.table>
        <p :if={@periods == []} id="no-away-periods" class="text-text-muted">
          No away periods.
        </p>
      </section>

      <section :if={not bot?(@standing) or @check_ins != []} id="check-ins" class="not-first:mt-8">
        <h2 class="heading">Check-ins</h2>
        <p :if={Standing.adds_time?(@standing)} class="hint">
          Record when you reach a member who has not been coming. It restarts their attendance
          clock.
        </p>
        <.page_actions id="check-ins-actions">
          <:action
            :if={Standing.adds_time?(@standing)}
            id="record-check-in"
            navigate={~p"/teams/#{@current_team}/members/#{@member.id}/standing/check-ins/new"}
          >
            Record check-in
          </:action>
        </.page_actions>
        <.row_count count={length(@check_ins)} noun="check-ins" id="check-ins-count" />
        <.table
          :if={@check_ins != []}
          id="check-in-list"
          rows={@check_ins}
          row_id={&"check-in-#{&1.id}"}
          class="table-striped"
        >
          <:col :let={check_in} label="Date" class="w-px whitespace-nowrap">
            <.date_cell value={check_in.checked_in_on} timezone={@member.team.timezone} />
          </:col>
          <:col :let={check_in} label="What they heard">
            {check_in.note}
            <div class="text-text-muted">{check_in_by(check_in)}</div>
          </:col>
          <:col :let={check_in} label="" class="w-px whitespace-nowrap">
            <.button
              id={"delete-check-in-#{check_in.id}"}
              size={:sm}
              variant={:danger}
              phx-click="delete-check-in"
              phx-value-id={check_in.id}
              data-confirm={"Delete the check-in from #{Service.Format.date_short(check_in.checked_in_on)}? It no longer restarts #{@member.name}'s attendance clock."}
            >
              Delete
            </.button>
          </:col>
        </.table>
        <p :if={@check_ins == []} id="no-check-ins" class="text-text-muted">No check-ins yet.</p>
      </section>

      <%!-- Team admins only: Your membership never shows a tally (#650). --%>
      <section :if={@no_shows != []} id="no-shows" class="not-first:mt-8">
        <h2 class="heading">No-shows in {@year}</h2>
        <p class="hint">Activities {@member.name} signed up for and did not arrive at.</p>
        <.row_count count={length(@no_shows)} noun="no-shows" id="no-shows-count" />
        <.table
          id="no-show-list"
          rows={@no_shows}
          row_id={&"no-show-#{&1.id}"}
          class="table-striped"
        >
          <:col :let={no_show} label="Activity">
            <.activity_cell
              activity={no_show.activity}
              team={@current_team}
              path={~p"/teams/#{@current_team}/activities/#{no_show.activity.id}/attendance"}
            />
          </:col>
          <:col :let={no_show} label="Date" class="w-px whitespace-nowrap">
            <.date_cell activity={no_show.activity} timezone={@member.team.timezone} />
          </:col>
          <:col :let={no_show} label="Followed up">
            {no_show.note}
            <div class="text-text-muted">{no_show_followed_up(no_show, @member.team.timezone)}</div>
          </:col>
        </.table>
      </section>

      <.change_standing
        :if={not change_standing_first?(@standing)}
        member={@member}
        standing={@standing}
        equipment={@equipment}
        service={@service}
        retiring_group={@retiring_group}
        looks_like_bot?={@looks_like_bot?}
      />
    </.member_page>
    """
  end

  # For these members, changing their standing is what the team admin came to finish.
  defp change_standing_first?(standing), do: Standing.kind(standing) not in [:active, :away]

  attr :member, :map, required: true
  attr :standing, :any, required: true
  attr :equipment, :list, required: true
  attr :service, :string, required: true
  attr :retiring_group, :any, required: true, doc: "the team's Retiring group, or nil"
  attr :looks_like_bot?, :boolean, required: true

  defp change_standing(assigns) do
    ~H"""
    <section id="standing" class="not-first:mt-8">
      <h2 class="heading">Change standing</h2>
      <%!-- The answer, not an intro: body colour, not .lead's muted grey. --%>
      <p id="standing-now" class="text-lg font-semibold mb-4">{Standing.text(@standing)}</p>
      <p :if={@standing == :retired and @member.left_at} id="retired-on">
        {@member.name} retired on {Service.Format.date_long(@member.left_at, @member.team.timezone)}.
      </p>
      <p :if={@standing == :retiring} id="retiring-items">
        {held_text(@member, @equipment, @service)}
      </p>
      <p :if={@standing == :not_a_person} class="hint">
        A bot or a shared account. It logs in and gets email like any member, as a team admin
        if it has that access. SAR Duty never counts it or offers it when you pick people.
      </p>
      <%!-- A retired bot: Retired wins the badge, so say what it still is. --%>
      <p :if={@standing == :retired and @member.not_a_person} id="still-not-a-person">
        {@member.name} is marked as not a person.
      </p>
      <p :if={@looks_like_bot?} id="not-a-person-suggestion" class="hint">
        This looks like a bot: no email, no mobile phone, and no attendance.
      </p>
      <p :if={not @member.not_a_person} id="standing-hint" class="hint">
        <span :if={@retiring_group && @standing != :retired}>
          Retiring members cannot log in, and SAR Duty stops counting and contacting them.
        </span>
        <span :if={@standing != :retired}>
          Mark as retired retires them in {@service} too, and they keep their attendance and
          letters.
        </span>
        Not a person is for a bot or a shared account.
      </p>
      <.form_actions>
        <.button
          :if={@retiring_group && @standing not in [:retired, :not_a_person, :retiring]}
          id="mark-retiring"
          type="button"
          phx-click="mark-retiring"
          phx-disable-with="Marking as retiring…"
          data-confirm={"Mark #{@member.name} as retiring? They can't log in to SAR Duty from now on. Take away their #{@service} access too."}
        >
          Mark as retiring
        </.button>
        <.button
          :if={@retiring_group && @standing == :retiring}
          id="unmark-retiring"
          type="button"
          phx-click="unmark-retiring"
          phx-disable-with="Marking as not retiring…"
          data-confirm={"Mark #{@member.name} as not retiring? SAR Duty counts them again, and they can log in unless they have No access in #{@service}."}
        >
          Mark as not retiring
        </.button>
        <.button
          :if={@standing == :retired}
          id="mark-rejoined"
          type="button"
          phx-click="mark-rejoined"
          phx-disable-with="Marking as rejoined…"
          data-confirm={"Mark #{@member.name} as rejoined? #{@service} makes them a current member again.#{no_access_text(@member, @service)}"}
        >
          Mark as rejoined
        </.button>
        <.button
          :if={not @member.not_a_person}
          id="mark-not-a-person"
          type="button"
          phx-click="mark-not-a-person"
          phx-disable-with="Marking as not a person…"
          data-confirm={"Mark #{@member.name} as not a person? SAR Duty stops counting them and offering them when you pick people."}
        >
          Mark as not a person
        </.button>
        <.button
          :if={@member.not_a_person}
          id="mark-person"
          type="button"
          phx-click="mark-person"
          phx-disable-with="Marking as a person…"
          data-confirm={"Mark #{@member.name} as a person? SAR Duty counts it again and offers it when you pick people."}
        >
          Mark as a person
        </.button>
        <.button
          :if={@standing != :retired}
          id="mark-retired"
          type="button"
          variant={:danger}
          phx-click="mark-retired"
          phx-disable-with="Marking as retired…"
          data-confirm={"Mark #{@member.name} as retired today?"}
        >
          Mark as retired
        </.button>
      </.form_actions>
    </section>
    """
  end

  # "Avery Chen holds 3 items. Get them back …" The Equipment tab lists them. D4H refuses
  # to retire a member who holds any (#1053), and only its web app moves an item.
  defp held_text(member, [], _service), do: "#{member.name} holds no items."

  defp held_text(member, [_item], service),
    do:
      "#{member.name} holds 1 item. Get it back and move it in #{service} before you retire them."

  defp held_text(member, equipment, service),
    do:
      "#{member.name} holds #{length(equipment)} items. Get them back and move them in #{service} before you retire them."

  # SAR Duty gives a Records member their access back; only D4H's web app can for D4H.
  defp no_access_text(member, service) do
    if Member.no_access?(member) and not D4H.records?(member.team),
      do: " They cannot log in until you change their No access in #{service}.",
      else: ""
  end

  defp added_text(nil), do: ""

  defp added_text(period),
    do: " Added #{Service.Format.date_span(period.starts_on, period.ends_on)} as an away period."

  defp bot?(standing), do: standing == :not_a_person

  # "away period from Sep 8, 2026 (Parental leave)", for a confirmation that names it.
  defp period_name(period),
    do: "away period from #{Service.Format.date_short(period.starts_on)} (#{period.reason})"

  defp no_show_followed_up(%{followed_up_at: nil}, _timezone), do: "Not followed up"

  defp no_show_followed_up(no_show, timezone) do
    by = if no_show.followed_up_by_user, do: " by #{no_show.followed_up_by_user.email}"
    "Followed up#{by}, #{Service.Format.date_short(no_show.followed_up_at, timezone)}"
  end

  defp check_in_by(%{user: %{email: email}}), do: "Recorded by #{email}"
  defp check_in_by(_check_in), do: "Recorded by a team admin"
end
