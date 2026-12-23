defmodule Web.MemberStandingLive do
  use Web, :live_view_app_layout

  import Web.Components.MemberPage
  import Web.Components.OffCall

  alias App.Model.EquipmentItem
  alias App.Model.Group
  alias App.Model.GroupMember
  alias App.Model.Member
  alias App.Model.MemberAwayPeriod
  alias App.Model.MemberCheckIn
  alias App.Model.Milestone
  alias App.Model.NoShow
  alias App.Model.OffCallTime
  alias App.Model.OnCall
  alias App.Model.Standing
  alias App.Operation.DeleteAwayPeriod
  alias App.Operation.DeleteCheckIn
  alias App.Operation.EndAwayPeriod
  alias App.Operation.EndOffCall
  alias App.Operation.SetGroupMember
  alias App.Operation.SetMemberNotAPerson
  alias App.Operation.SetMemberRetired
  alias App.Repo
  alias App.ViewData.OffCallTimes
  alias Web.Components.MemberSidebar
  alias Web.OnCallText

  # A member's standing (#366), and the one place a team admin changes it (#1053): Active,
  # away for a dated period, retiring, retired, or not a person, and the team's check-ins
  # with them. Away periods, check-ins, and Not a person are SAR Duty's own, never sent.
  # Retiring is the team's Retiring group (#514), so marking a member retiring adds them
  # to it, through SetGroupMember like the Groups tab. Mark as retired and Mark as
  # rejoined are D4H's retire and unretire. Adding an away period or a check-in is its own
  # page (Web.MemberStandingFormLive), so the tab reads as the member's standing. Members
  # don't see this page. While On call is on, their off call times come first (#1267):
  # times not to call them, over days not to expect them at all.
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

  def handle_event("end-off-call", _params, socket) do
    %{current_team: team, current_user: user, member: member} = socket.assigns

    socket =
      case EndOffCall.call(team, member.id, :team_admin, user) do
        {:ok, _on_call} -> put_flash(socket, :info, "Off call ended.")
        {:error, reason} -> put_flash(socket, :error, OnCall.refusal(reason, member))
      end

    {:noreply, load_standing(socket)}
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
      {:ok, saved, away_period} ->
        text = if retired?, do: "retired", else: "rejoined"

        {:noreply,
         socket
         |> assign(:member, %{saved | team: member.team})
         |> put_flash(:info, "Marked #{member.name} as #{text}.#{added_text(away_period)}")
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

  defp marked_retiring(:ok, socket, text) do
    message = "Marked #{socket.assigns.member.name} as #{text}."
    {:noreply, socket |> clear_flash() |> put_flash(:info, message) |> load_standing()}
  end

  defp marked_retiring({:error, text}, socket, _text),
    do: {:noreply, socket |> load_standing() |> put_flash(:error, text)}

  defp load_standing(socket) do
    member = socket.assigns.member
    team = Repo.reload!(member.team)
    now = DateTime.utc_now()
    today = Service.Period.today(now, team.timezone)
    periods = MemberAwayPeriod.for_member(member)
    retiring? = team |> Standing.retiring_ids() |> MapSet.member?(member.id)
    year = Service.YearRange.year_in(now, team.timezone)

    socket
    |> assign(
      now: now,
      on_call: OffCallTimes.on_call(team, member, now),
      waiting: OffCallTimes.waiting(team, member, now),
      can_have_off_call?: OnCall.can_have?(team, member, now)
    )
    |> assign(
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

      <.off_call
        :if={@on_call != nil and Standing.adds_time?(@standing)}
        member={@member}
        on_call={@on_call}
        waiting={@waiting}
        can_have?={@can_have_off_call?}
        periods={@periods}
        now={@now}
        team={@current_team}
        service={@service}
      />

      <section :if={not bot?(@standing) or @periods != []} id="away-periods" class="not-first:mt-8">
        <h2 class="heading">Away periods</h2>
        <p :if={Standing.adds_time?(@standing)} class="hint">
          Days not to expect {@member.name} at anything, such as during parental leave.
          <span :if={@on_call}>They are off call too.</span>
          Their attendance clock starts again when they are back, and they never see the reason.
        </p>
        <.page_actions id="away-periods-actions" primary={@on_call == nil or @on_call.starts_off?}>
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
            <.waiting_hint
              :if={Date.after?(period.starts_on, @today)}
              time={period}
              waiting={@waiting}
              service={@service}
            />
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
              phx-disable-with="Ending…"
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
              phx-disable-with="Deleting…"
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

  attr :member, :map, required: true
  attr :on_call, OnCall, required: true
  attr :waiting, :map, required: true, doc: "an App.Operation.MatchOffCall.Waiting"
  attr :can_have?, :boolean, required: true, doc: "from App.Model.OnCall.can_have?/3"
  attr :periods, :list, required: true
  attr :now, :any, required: true
  attr :team, :map, required: true
  attr :service, :string, required: true

  defp off_call(%{on_call: %{starts_off?: true}} = assigns) do
    ~H"""
    <section id="off-call" class="not-first:mt-8">
      <h2 class="heading">Off call</h2>
      <p id="starts-off-call">
        {@member.name} is off call unless they add on call time in {@service}.
      </p>
    </section>
    """
  end

  defp off_call(assigns) do
    assigns = assign(assigns, :times, OnCall.times(assigns.on_call))

    ~H"""
    <section id="off-call" class="not-first:mt-8">
      <h2 class="heading">Off call</h2>
      <p :if={@on_call.on?} class="hint">
        Times not to call {@member.name} for incidents. They can still come to exercises and events.
      </p>
      <div :if={not @on_call.on?} class="mb-4">
        <p id="off-call-now" class="text-lg font-semibold mb-0">
          {now_text(@on_call, @now, @team)}
        </p>
        <p :if={away_waits?(@periods, @waiting, @now, @team)} id="off-call-away-waiting" class="hint">
          {OnCallText.missing(@service)}
        </p>
      </div>
      <.page_actions id="off-call-actions" primary={@can_have?}>
        <:action
          :if={@can_have?}
          id="add-off-call"
          navigate={~p"/teams/#{@team}/on-call/new?#{[member: @member.id, tab: :standing]}"}
        >
          Add off call
        </:action>
      </.page_actions>
      <.row_count count={length(@times)} noun="times" id="off-call-count" />
      <.table
        :if={@times != [] or @waiting.still != []}
        id="off-call-list"
        rows={@times ++ @waiting.still}
        row_id={&off_call_row_id/1}
        class="table-striped table-stack"
      >
        <:col :let={time} label="When" class="stack-title">
          {OnCallText.when_text(time, @now, @team)}
          <.waiting_hint time={time} waiting={@waiting} service={@service} />
        </:col>
        <:col :let={time} label="Note" class="w-1/3 stack-optional">
          <span :if={is_struct(time, OffCallTime)}>{time.note}</span>
        </:col>
        <:col :let={time} label="" class="stack-optional w-px whitespace-nowrap">
          <.time_actions
            :if={is_struct(time, OffCallTime)}
            time={time}
            on_call={@on_call}
            member={@member}
            team={@team}
            service={@service}
          />
        </:col>
      </.table>
      <p
        :if={@times == [] and @waiting.still == [] and @on_call.on?}
        id="no-off-call"
        class="text-text-muted"
      >
        No off call times.
      </p>
    </section>
    """
  end

  attr :time, OffCallTime, required: true
  attr :on_call, OnCall, required: true
  attr :member, :map, required: true
  attr :team, :map, required: true
  attr :service, :string, required: true

  defp time_actions(assigns) do
    ~H"""
    <.button
      :if={OnCall.can_end?(@on_call) and @time in @on_call.covering}
      id={"end-off-call-#{@time.id}"}
      size={:sm}
      phx-click="end-off-call"
      phx-disable-with="Ending…"
      data-confirm={OnCallText.end_question(@on_call, @member.name)}
    >
      End off call
    </.button>
    <.button
      :if={not OffCallTime.repeat?(@time)}
      id={"change-off-call-#{@time.id}"}
      size={:sm}
      navigate={~p"/teams/#{@team}/on-call/#{@time.id}/edit?#{[tab: :standing]}"}
    >
      Change
    </.button>
    <span :if={OffCallTime.repeat?(@time)} class="text-text-muted">
      {OnCallText.change_there(@service)}
    </span>
    """
  end

  # The away period itself is in the table under this one.
  defp now_text(%OnCall{away?: true, until: %Date{} = last_day}, now, team),
    do: "Off call while away, until #{OnCallText.until(last_day, now, team)}"

  defp now_text(on_call, now, team), do: OnCallText.state(on_call, now, team)

  # A period to come says so in its own row.
  defp away_waits?(periods, waiting, now, team) do
    today = Service.Period.today(now, team.timezone)

    Enum.any?(
      periods,
      &(MemberAwayPeriod.current?(&1, today) and MapSet.member?(waiting.periods, &1.id))
    )
  end

  defp off_call_row_id(%OffCallTime{id: id}), do: "off-call-#{id}"
  defp off_call_row_id(still), do: "off-call-in-d4h-#{DateTime.to_unix(still.starts_at)}"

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
          data-confirm={"Mark #{@member.name} as not retiring? They can log in to SAR Duty again, and SAR Duty counts them again."}
        >
          Mark as not retiring
        </.button>
        <.button
          :if={@standing == :retired}
          id="mark-rejoined"
          type="button"
          phx-click="mark-rejoined"
          phx-disable-with="Marking as rejoined…"
          data-confirm={"Mark #{@member.name} as rejoined? #{@service} makes them a current member again."}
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
