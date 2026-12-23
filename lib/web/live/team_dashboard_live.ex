defmodule Web.TeamDashboardLive do
  use Web, {:live_view_app_layout, access: :team}

  import Web.Components.ActivityMap
  import Web.Components.Chart
  import Web.Components.ActivityPanel
  import Web.Components.OpenInMaps
  import Web.Components.PersonHead
  import Web.Components.ReportChart, only: [report_stat: 1]

  alias App.Adapter.D4H
  alias App.Model.Activity
  alias App.Model.Attendance
  alias App.Model.Certificate
  alias App.Model.Chore
  alias App.Model.Member
  alias App.Model.MemberCard
  alias App.Model.MemberPhoto
  alias App.Model.OnCall
  alias App.Model.SafetyReport
  alias App.Model.SignRequest
  alias App.Model.Team
  alias App.Model.Trip
  alias App.Model.WhiteboardNote
  alias App.Operation.AskForPhoto
  alias App.Operation.AskToSign
  alias App.Operation.SaveSafetyReport
  alias App.Operation.SnoozeAttentionItem
  alias App.ViewData.ActivityTravel
  alias App.ViewData.CheckDue
  alias App.ViewData.EquipmentList
  alias App.ViewData.MemberRecords
  alias App.ViewData.MemberToDo
  alias App.ViewData.OffCallTimes
  alias App.ViewData.TeamAttention
  alias App.ViewData.TeamDashboardViewData
  alias App.Worker.RefreshTeamDataWorker
  alias App.Worker.SyncTeamChangesWorker
  alias Service.Format
  alias Web.Components.Reply
  alias Web.Components.ReplyControl
  alias Web.Components.ReportChart
  alias Web.Components.TeamSettingsTabs
  alias Web.OnCallText
  alias Web.WhiteboardText

  # The top half is what needs doing: what's next, and what needs a team admin. The lower
  # half is the team's year, loaded after it so the work never waits on the charts (#205).
  #
  # Members open it too (#406) and see what a team admin sees: Next up, Coming up, and
  # the team's year, plus For you to do. A member replies to the activities they're
  # invited to from Next up and Coming up (#444). Team admins also get Take attendance,
  # Needs attention, and Refresh now. A team admin who is a member gets both lists.
  # Everyone reads the whiteboard (#515) in a strip under Next up: its Important notes, or
  # its newest, at most 2. Posting and archiving are on the Whiteboard page.

  # How the dialog names each Snooze length (#751). No forever; a week is picked.
  @snooze_labels %{day: "For a day", week: "For a week", month: "For a month"}

  def mount(_params, _session, socket) do
    current_team = socket.assigns.current_team

    if connected?(socket) do
      Phoenix.PubSub.subscribe(App.PubSub, Team.topic(current_team.id))
      # Opening the dashboard catches up with D4H rather than waiting for the next sync.
      if socket.assigns.team_admin?,
        do: SyncTeamChangesWorker.enqueue_if_stale(current_team, DateTime.utc_now())
    end

    socket =
      socket
      |> assign(page_title: current_team.name)
      |> assign(org_name: WhiteboardText.org_name(current_team))
      |> assign(show_more_attention?: false, reload_pending?: false)
      |> assign_page(current_team)

    {:ok, socket}
  end

  defp assign_page(socket, team), do: socket |> assign_top_half(team) |> assign_pulse(team)

  defp assign_top_half(socket, team) do
    now = DateTime.utc_now()

    socket
    |> assign(now: now)
    |> assign(
      view_data:
        TeamDashboardViewData.build(team, now,
          attention?: socket.assigns.team_admin?,
          member: writer(socket.assigns, team)
        )
    )
    |> assign(has_logo: Team.has_logo?(team))
    |> assign_notes(team, now)
    |> assign(replier: Reply.replier(socket.assigns, now))
    |> assign_replies()
    |> assign_member(now)
  end

  # A team admin who doesn't log in as a member writes as their member by email.
  defp writer(assigns, team),
    do:
      SaveSafetyReport.writer(
        team,
        assigns.current_member,
        assigns.team_admin?,
        assigns.current_user
      )

  defp assign_notes(socket, team, now) do
    notes = if Team.whiteboard?(team), do: WhiteboardNote.live(team, now), else: []
    {shown, more} = WhiteboardNote.for_dashboard(notes)
    assign(socket, notes: shown, more_notes: more)
  end

  # Next up's count, and the replier's invitations to Next up and Coming up, again after
  # a reply.
  defp assign_replies(socket) do
    %{current_team: team, view_data: view_data, replier: replier} = socket.assigns
    ids = Enum.map(List.wrap(view_data.next_up) ++ view_data.coming_up, & &1.id)

    assign(socket,
      counts: Attendance.reply_counts(team, ids),
      invitations: if(replier, do: Attendance.invitations(replier, ids), else: %{})
    )
  end

  # What a member has to do, from Your membership's records. A team admin who doesn't
  # log in as a member still gets the forms they're asked to sign (#993) and their own
  # declined safety reports, as their own member by email.
  defp assign_member(%{assigns: %{current_member: nil, team_admin?: true}} = socket, now) do
    %{current_team: team, current_user: user} = socket.assigns

    case Member.find_by_email(team, user.email, now) do
      nil ->
        assign(socket, to_do: [])

      member ->
        items = [
          safety_reports: declined_safety_reports(team, member),
          sign: sign(member, team, now),
          checks: checks_due(team, member, now)
        ]

        assign(socket, to_do: MemberToDo.items(nil, false, [], items))
    end
  end

  defp assign_member(%{assigns: %{current_member: nil}} = socket, _now),
    do: assign(socket, to_do: [])

  defp assign_member(%{assigns: %{current_member: member}} = socket, now) do
    # Only a team with ID cards on offers one, as Your membership does.
    card = if member.team.id_cards_enabled, do: MemberCard.find_current(member.team, member)
    in_wallet? = card != nil and MemberCard.in_wallet?(card)
    qualifications = MemberRecords.qualifications(member, now)

    assign(socket,
      to_do:
        MemberToDo.items(
          card,
          in_wallet?,
          qualifications,
          now_due(member, now) ++
            waiting_on_member(member) ++ photos(member, now) ++ travel(member, now)
        )
    )
  end

  defp now_due(member, now) do
    [
      on_call: OffCallTimes.on_call(member.team, member, now),
      sign: sign(member, member.team, now),
      checks: checks_due(member.team, member, now)
    ]
  end

  defp waiting_on_member(member) do
    team = member.team

    [
      chores:
        if(Team.chores?(team), do: Chore.get_all_for_member(member, status: :declined), else: []),
      certificates:
        if(Team.certificates?(team), do: Certificate.get_open_for_member(member), else: []),
      safety_reports: declined_safety_reports(team, member)
    ]
  end

  defp checks_due(team, member, now) do
    if Team.checklists?(team), do: CheckDue.due_now_for(team, member, now), else: []
  end

  defp declined_safety_reports(team, member) do
    if Team.safety_reports?(team), do: SafetyReport.get_declined_for_member(member), else: []
  end

  # A team admin's ask for a photo (#1030), until one is added, the photo they added
  # that a team admin declined (#1029), until they add another, and whether they have no
  # photo to add: one that waits counts as added. Not a person has no face to add.
  defp photos(%{team: team} = member, now) do
    if Team.member_photos?(team) do
      [
        photo_ask: AskForPhoto.open_for(team, member, now),
        declined_photo: MemberPhoto.declined_for_member(member),
        no_photo?:
          !member.has_photo and !member.not_a_person and
            MemberPhoto.waiting_for_member(member) == nil
      ]
    else
      []
    end
  end

  # The forms a team admin asked the member to sign that still ask them (#993).
  defp sign(member, team, now) do
    for request <- SignRequest.open_for_member(member),
        request = AskToSign.current(%{request | team: team}, now),
        do: %{request: request, asked_by: Member.name_for_user(team, request.asked_by, now)}
  end

  # Travel to confirm or set, only on the activities that have travel (#230).
  defp travel(%{team: %Team{travel_enabled: false}}, _now), do: []

  defp travel(member, now) do
    travel? = &Activity.travel?(member.team, &1.activity)

    [
      trips: member |> Trip.unchecked_for_member() |> Enum.filter(travel?),
      unset: member |> Trip.unset_for_member(now) |> Enum.filter(travel?)
    ]
  end

  # The lower half: the built-in chart reports (#826), on one Context, after the top.
  defp assign_pulse(socket, team) do
    team_admin? = socket.assigns.team_admin?

    assign_async(socket, :pulse, fn -> {:ok, %{pulse: build_pulse(team, team_admin?)}} end,
      reset: false
    )
  end

  defp build_pulse(team, team_admin?) do
    now = DateTime.utc_now()
    charts = TeamDashboardViewData.chart_reports(team, now, team_admin?)
    map = charts["where-the-team-went"]

    %{
      charts: charts,
      now: now,
      map: ReportChart.map(map.chart, map.records, team, now, {520, 380})
    }
  end

  def render(assigns) do
    ~H"""
    <.person_head id="team-head" class="team-head mb-6" name={@current_team.name}>
      <:picture>
        <img
          :if={@has_logo}
          id="team-logo"
          src={Web.TeamController.logo_url(@current_team, :fit)}
          class="team-head-logo"
          alt="Team logo"
        />
        <span :if={!@has_logo} id="team-initials" class="team-head-logo is-initials">
          {Web.Navigation.team_initials(@current_team.name)}
        </span>
      </:picture>
      <:line>
        <.refresh_line
          team={@current_team}
          view_data={@view_data}
          now={@now}
          team_admin?={@team_admin?}
        />
      </:line>
    </.person_head>

    <.next_up_card
      :if={@view_data.next_up}
      team={@current_team}
      activity={@view_data.next_up}
      counts={@counts[@view_data.next_up.id]}
      reply={reply_assigns(assigns, @view_data.next_up)}
      maps_app={@current_user.maps_app}
      now={@now}
      team_admin?={@team_admin?}
    />

    <.whiteboard
      :if={@notes != []}
      team={@current_team}
      notes={@notes}
      more={@more_notes}
      org_name={@org_name}
    />

    <div class="card-grid items-start">
      <.coming_up
        team={@current_team}
        activities={@view_data.coming_up}
        replies={Enum.map(@view_data.coming_up, &reply_assigns(assigns, &1))}
        counts={@counts}
        now={@now}
      />
      <div class="card-stack span-6">
        <.needs_attention
          :if={@team_admin?}
          team={@current_team}
          items={@view_data.attention}
          more={@view_data.more_attention}
          show_more?={@show_more_attention?}
          snoozed={@view_data.snoozed}
        />
        <.to_do :if={@current_member || @to_do != []} team={@current_team} items={@to_do} />
      </div>
    </div>

    <.async_result :let={pulse} assign={@pulse}>
      <:loading>
        <p id="pulse-loading" class="chart-caption">Drawing the charts…</p>
      </:loading>
      <:failed>
        <p id="pulse-failed" class="chart-caption">
          The charts cannot load. Reload the page.
        </p>
      </:failed>
      <.pulse team={@current_team} charts={pulse.charts} map={pulse.map} team_admin?={@team_admin?} />
    </.async_result>
    """
  end

  attr :team, :map, required: true
  attr :view_data, :map, required: true
  attr :now, :any, required: true
  attr :team_admin?, :boolean, required: true

  # When SAR Duty last refreshed, Refresh now for team admins, and Open D4H for everyone
  # on a D4H team. While a refresh runs, its progress takes the line and Refresh now
  # goes, so nobody presses it twice.
  defp refresh_line(assigns) do
    assigns = assign(assigns, :refreshing?, refreshing?(assigns.view_data))

    ~H"""
    <.spinner :if={@refreshing?} id="refreshing" class="text-link">
      {refreshing_text(@view_data.refresh_result)}
    </.spinner>
    <span :if={!@refreshing?} id="d4h-updated">{refreshed_ago(@team, @now)}</span>
    <span :if={@team_admin? and !@refreshing?}>
      <span aria-hidden="true">·</span>
      <.button id="refresh-now" type="button" variant={:link} size={:sm} phx-click="refresh">
        Refresh now
      </.button>
    </span>
    <span :if={!D4H.records?(@team)} class="whitespace-nowrap">
      <span aria-hidden="true">·</span>
      <.a id="open-d4h" external={true} href={D4H.build_url(@team, "/dashboard")}>Open in {D4H.service_name(
        @team
      )}</.a>
    </span>
    """
  end

  # The reply control's assigns for an activity, or nil when the replier can't reply to
  # it: not invited, or it has started.
  defp reply_assigns(assigns, activity) do
    invitation = assigns.invitations[activity.id]

    if Reply.open?(invitation, activity, assigns.now) do
      %{
        team: assigns.current_team,
        activity: activity,
        member: assigns.replier,
        invitation: invitation,
        user: assigns.current_user,
        viewing_as: assigns.viewing_as
      }
    end
  end

  attr :team, :map, required: true
  attr :activity, :map, required: true
  attr :counts, :map, required: true
  attr :reply, :map, default: nil, doc: "the reply control's assigns, nil for none"
  attr :maps_app, :string, required: true
  attr :now, :any, required: true
  attr :team_admin?, :boolean, required: true

  # The team's next activity, the same panel as the activity's page, with its title and
  # place. Its count goes in the place's line rather than a line of its own.
  defp next_up_card(assigns) do
    ~H"""
    <.activity_panel
      id="next-up"
      label="Next up"
      activity={@activity}
      team={@team}
      now={@now}
      take_attendance?={Activity.take_attendance?(@activity, @team_admin?, @now)}
    >
      <.activity_kind_mark activity={@activity} class="text-sm" />
      <h2 class="activity-panel-title">
        <.a navigate={~p"/teams/#{@team}/activities/#{@activity.id}"}>{@activity.title}</.a>
      </h2>
      <p id="next-up-hint" class="hint">
        <span class="with-badge">
          {where_and_when(@activity, @counts, @now)}
          <.need_badge id="next-up-need" activity={@activity} counts={@counts} now={@now} />
        </span>
      </p>
      <.open_in_maps
        id="next-up-maps"
        app={@maps_app}
        coordinate={Activity.pin(@activity)}
        address={@activity.address}
        label={@activity.title}
      />
      <:reply :if={@reply}>
        <.live_component module={ReplyControl} id="next-up-reply" {@reply} />
      </:reply>
    </.activity_panel>
    """
  end

  # "Murrin Park · in 3 hours · 6 signed up", without the place when D4H has none.
  defp where_and_when(activity, counts, now) do
    started? = Activity.started?(activity, now)

    [
      activity.address,
      Format.starts_in(activity.started_at, now),
      Reply.yes_text(counts, started?)
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" · ")
  end

  attr :team, :map, required: true
  attr :activities, :list, required: true
  attr :replies, :list, required: true, doc: "each activity's reply assigns, or nil"
  attr :counts, :map, required: true, doc: "`Attendance.reply_counts/2` by activity id"
  attr :now, :any, required: true

  # The title is each row's link, so a row can hold the reply's buttons.
  defp coming_up(assigns) do
    ~H"""
    <section id="coming-up" class="card span-6">
      <header>
        <h2 class="chart-title">Coming up</h2>
        <span class="hint">Next 14 days</span>
      </header>
      <p :if={@activities == []} id="coming-up-empty" class="chart-caption">
        No activities planned.
      </p>
      <ul :if={@activities != []} id="coming-up-list" class="dash-list">
        <li
          :for={{activity, reply} <- Enum.zip(@activities, @replies)}
          id={"coming-up-#{activity.id}"}
        >
          <.coming_up_row
            team={@team}
            activity={activity}
            counts={@counts[activity.id]}
            reply={reply}
            now={@now}
          />
        </li>
      </ul>
      <footer class="action flex flex-wrap gap-x-6 gap-y-1">
        <.a navigate={~p"/teams/#{@team}/activities?when=upcoming"}>All upcoming activities</.a>
        <.a id="coming-up-calendar" navigate={~p"/teams/#{@team}/activities/calendar"}>Calendar</.a>
      </footer>
    </section>
    """
  end

  attr :team, :map, required: true
  attr :activity, :map, required: true
  attr :counts, :map, required: true
  attr :reply, :map, default: nil
  attr :now, :any, required: true

  defp coming_up_row(assigns) do
    ~H"""
    <div class="dash-row">
      <div class="dash-row-when">
        <strong>{Format.day_coming_up(@activity.started_at, @now, @team.timezone)}</strong>
        <span class="text-text-muted">
          {Format.time_short(@activity.started_at, @team.timezone)}
        </span>
      </div>
      <div class="dash-row-title">
        <.activity_kind_mark activity={@activity} class="text-sm" />
        <span class="with-badge">
          <.a navigate={~p"/teams/#{@team}/activities/#{@activity.id}"}>{@activity.title}</.a>
          <.need_badge
            id={"coming-up-need-#{@activity.id}"}
            activity={@activity}
            counts={@counts}
            now={@now}
          />
        </span>
        <.live_component
          :if={@reply}
          module={ReplyControl}
          id={"coming-up-reply-#{@activity.id}"}
          size={:sm}
          {@reply}
        />
      </div>
    </div>
    """
  end

  attr :team, :map, required: true
  attr :items, :list, required: true
  attr :more, :list, required: true
  attr :show_more?, :boolean, required: true
  attr :snoozed, :list, required: true

  # An item with the ids behind it can be snoozed for the team (#751), with a
  # quiet alarm before its chevron, outside its link. Snoozed items wait under the count
  # on the title row, so they cost no height. Items past the first 7 wait behind
  # "+2 more", which shows them in place until the page reloads.
  defp needs_attention(assigns) do
    assigns =
      assign(assigns, :items, assigns.items ++ if(assigns.show_more?, do: assigns.more, else: []))

    ~H"""
    <section id="needs-attention" class="card">
      <header class="relative">
        <h2 class="chart-title">Needs attention</h2>
        <.snoozed :if={@snoozed != []} team={@team} items={@snoozed} />
      </header>
      <p :if={@items == []} id="needs-attention-empty" class="chart-caption">
        Nothing needs you right now.
      </p>
      <ul :if={@items != []} id="needs-attention-list" class="row-links attention">
        <li :for={item <- @items} id={"attention-#{item.key}"} class={"is-#{item.level}"}>
          <.row_link navigate={attention_path(@team, item)}>
            <span class="dash-row">
              <span class="attention-mark" aria-hidden="true"></span>
              <span class="dash-row-title">
                <strong class="text-link">{item.title}</strong>
                <span :if={item.detail} class="hint">{item.detail}</span>
              </span>
            </span>
          </.row_link>
          <button
            :if={TeamAttention.can_snooze?(item)}
            id={"snooze-#{item.key}"}
            type="button"
            class="row-link-tool"
            aria-label="Snooze"
            title="Snooze"
            phx-click="snooze"
            phx-value-key={item.key}
            data-confirm={"Snooze this item? #{item.title}. It leaves Needs attention for every team admin. #{TeamAttention.back_sooner(item)}"}
            data-confirm-button="Snooze"
            data-confirm-choices-label="For how long"
            data-confirm-choices={Jason.encode!(snooze_choices())}
            data-confirm-choice="week"
          >
            <.icon name="alarm-clock" size={:sm} />
          </button>
        </li>
      </ul>
      <p :if={@more != [] and !@show_more?} class="action mt-2 mb-0">
        <.a id="attention-more" href="#" icon="chevron-down" phx-click="show_more_attention">{Format.count(
          length(@more),
          one: "+%d more",
          many: "+%d more"
        )}</.a>
      </p>
    </section>
    """
  end

  defp snooze_choices do
    for period <- SnoozeAttentionItem.periods(),
        do: [Atom.to_string(period), Map.fetch!(@snooze_labels, period)]
  end

  attr :team, :map, required: true
  attr :items, :list, required: true

  # "1 snoozed", opening a menu of what's snoozed, by whom, and until when, each with Show
  # again. The menu hangs from the title row, so it spans the card.
  defp snoozed(assigns) do
    ~H"""
    <details id="attention-snoozed" class="attention-snoozed">
      <summary class="hint">
        {Format.count(length(@items), one: "%d snoozed", many: "%d snoozed")}
        <.icon name="chevron-down" size={:sm} />
      </summary>
      <ul class="menu">
        <li :for={item <- @items} id={"snoozed-#{item.key}"}>
          <span class="dash-row-title">
            <strong>{item.title}</strong>
            <span class="hint">{snoozed_line(item, @team)}</span>
          </span>
          <.button
            id={"show-again-#{item.key}"}
            size={:sm}
            phx-click="show_again"
            phx-value-key={item.key}
          >
            Show again
          </.button>
        </li>
      </ul>
    </details>
    """
  end

  # "Snoozed by Alex Chen until November 6, 2026"
  defp snoozed_line(%{snooze: snooze, snoozed_by: by}, team) do
    until = Format.date_long(snooze.until, team.timezone)
    if by, do: "Snoozed by #{by} until #{until}", else: "Snoozed until #{until}"
  end

  defp attention_path(team, %{key: :refresh}), do: ~p"/teams/#{team}/settings"

  defp attention_path(team, %{key: :long_abbreviated_name}),
    do: ~p"/teams/#{team}/settings/edit"

  # Where the first one missing is filled: Change team for the address, Signer for the rest.
  defp attention_path(team, %{key: :letter_settings, names: [name | _rest]}),
    do: TeamSettingsTabs.tab_path(team, TeamSettingsTabs.tab_for(name) || :general)

  defp attention_path(team, %{key: :key_rejected}), do: ~p"/teams/#{team}/settings/access-key"

  defp attention_path(team, %{key: key, year: year}) when key in [:untagged, :untagged_last_year],
    do: ~p"/teams/#{team}/reports/activities-with-no-hours-tag?#{[year: year]}"

  defp attention_path(team, %{key: key, year: year})
       when key in [:two_hours_tags, :two_hours_tags_last_year],
       do: ~p"/teams/#{team}/reports/activities-with-two-hours-tags?#{[year: year]}"

  defp attention_path(team, %{key: :team_contacts}),
    do: ~p"/teams/#{team}/settings/notifications/get-help"

  defp attention_path(team, %{key: :drafts}),
    do: ~p"/teams/#{team}/activities?status=draft&when=recent&sort=date-"

  defp attention_path(team, %{key: :missing_fields}),
    do: ~p"/teams/#{team}/reports/activities-missing-required-fields"

  defp attention_path(team, %{key: :expiring}),
    do: ~p"/teams/#{team}/qualifications?view=expiring"

  defp attention_path(team, %{key: :missing_details}),
    do: ~p"/teams/#{team}/reports/members-missing-details"

  # The item's own filters, from the team's attendance check (#366).
  defp attention_path(team, %{key: :not_seen, params: params}),
    do: ~p"/teams/#{team}/members?#{params}"

  defp attention_path(team, %{key: :watch_missing}), do: ~p"/teams/#{team}/settings/members"

  defp attention_path(team, %{key: :retiring_missing}), do: ~p"/teams/#{team}/settings/members"

  defp attention_path(team, %{key: :retiring}),
    do: ~p"/teams/#{team}/equipment?place=retiring"

  defp attention_path(team, %{key: :retiring_access}),
    do: ~p"/teams/#{team}/reports/members-who-can-log-in?standing=retiring&access=some"

  defp attention_path(team, %{key: :retiring_clear}),
    do: ~p"/teams/#{team}/reports/members-holding-items?standing=retiring&items=none"

  defp attention_path(team, %{key: :group_changes}), do: ~p"/teams/#{team}/groups"

  defp attention_path(team, %{key: :certificates}), do: ~p"/teams/#{team}/certificates"
  defp attention_path(team, %{key: :safety_reports}), do: ~p"/teams/#{team}/safety-reports"

  defp attention_path(team, %{key: :equipment_problems}),
    do: ~p"/teams/#{team}/checks?view=problems"

  defp attention_path(team, %{key: :member_photos, member_id: member_id}),
    do: ~p"/teams/#{team}/members/#{member_id}/card"

  defp attention_path(team, %{key: :member_photos}),
    do: ~p"/teams/#{team}/reports/members-with-a-photo-waiting"

  defp attention_path(team, %{key: key}) when key in [:chores, :chores_to_send],
    do: ~p"/teams/#{team}/chores"

  defp attention_path(team, %{key: key, activity_id: activity_id})
       when key in [:attendance_to_send, :no_shows],
       do: ~p"/teams/#{team}/activities/#{activity_id}/attendance"

  defp attention_path(team, %{key: :letters, year: year}),
    do: ~p"/teams/#{team}/tax-credit-letters?#{[year: year, letter: "to_email"]}"

  attr :team, :map, required: true
  attr :notes, :list, required: true
  attr :more, :integer, required: true
  attr :org_name, :string, default: nil

  # One line a note, its rule blue when Important, and no title: the grey says what it is.
  # A tap opens a clipped note in place; the full text is always in the markup, so a
  # screen reader reads it all.
  defp whiteboard(assigns) do
    ~H"""
    <section id="whiteboard" class="whiteboard" aria-labelledby="whiteboard-title">
      <h2 id="whiteboard-title" class="sr-only">Whiteboard</h2>
      <ul class="whiteboard-notes">
        <li
          :for={note <- @notes}
          id={"whiteboard-note-#{note.id}"}
          class={["whiteboard-note", note.important && "is-important"]}
        >
          <p
            class="whiteboard-text"
            phx-click={JS.toggle_class("is-open", to: "#whiteboard-note-#{note.id}")}
          >
            <span :if={note.important} class="sr-only">Important:</span>
            <span :if={!WhiteboardNote.team_note?(note)} class="text-text-muted">
              {WhiteboardText.speaker(@org_name)}
            </span>
            <WhiteboardText.note_text note={note} tag={false} />
          </p>
          <WhiteboardText.note_link note={note} class="whiteboard-link" />
        </li>
      </ul>
      <p :if={@more > 0} class="action whiteboard-more">
        <.a id="whiteboard-more" navigate={~p"/teams/#{@team}/whiteboard"}>{Format.count(
          @more,
          one: "%d more note",
          many: "%d more notes"
        )}</.a>
      </p>
    </section>
    """
  end

  attr :team, :map, required: true
  attr :items, :list, required: true

  # What a member has to do (#389), moved here from their old overview (#406).
  defp to_do(assigns) do
    ~H"""
    <section id="to-do" class="card">
      <header>
        <h2 class="chart-title">For you to do</h2>
      </header>
      <p :if={@items == []} id="to-do-empty" class="chart-caption">Nothing to do right now.</p>
      <ul :if={@items != []} id="to-do-list" class="divide-y divide-border-subtle">
        <.to_do_item :for={item <- @items} team={@team} item={item} />
      </ul>
    </section>
    """
  end

  attr :team, :map, required: true
  attr :item, :map, required: true

  # Only while Yours has End off call does the hint offer it: not while they are away too.
  defp to_do_item(%{item: %{key: :off_call}} = assigns) do
    until = OnCallText.until(assigns.item.on_call.until, DateTime.utc_now(), assigns.team)
    assigns = assign(assigns, :until, until)

    ~H"""
    <li id="to-do-off-call" class="py-3">
      <.a navigate={~p"/teams/#{@team}/on-call?#{[view: :yours]}"} class="font-semibold">You are off call until {@until}</.a>
      <span :if={OnCall.can_end?(@item.on_call)} class="hint block">
        Back early? End off call so the team can call you.
      </span>
    </li>
    """
  end

  # A form a team admin asked them to sign (#993), opening its sign page.
  defp to_do_item(%{item: %{key: :sign}} = assigns) do
    ~H"""
    <li id={"to-do-sign-#{@item.request.id}"} class="py-3">
      <.a
        navigate={
          ~p"/teams/#{@team}/activities/#{@item.request.activity_id}/forms/#{@item.request.form_id}/sign"
        }
        class="font-semibold"
      >Sign {@item.request.title}</.a>
      <span class="hint block">
        {@item.request.activity.title} · {@item.asked_by || "A team admin"} asked {Format.month_day(
          @item.request.asked_at,
          @team.timezone
        )}
      </span>
    </li>
    """
  end

  defp to_do_item(%{item: %{key: :check, items: [item]}} = assigns) do
    assigns =
      assign(assigns,
        one: item,
        today: Service.Period.today(DateTime.utc_now(), assigns.team.timezone),
        where: EquipmentList.where_of(item)
      )

    ~H"""
    <li id={"to-do-check-#{@item.checklist.id}"} class="py-3">
      <.a
        navigate={
          ~p"/teams/#{@team}/equipment/#{@one.id}/checks/new?#{[checklist: @item.checklist.id]}"
        }
        class="font-semibold"
      >{@item.checklist.name} is {if Date.before?(@item.due, @today), do: "overdue", else: "due today"}</.a>
      <span class="hint block">
        {Enum.join(Enum.reject([@one.title, @where], &is_nil/1), " · ")}. Scan its sticker, or start it here.
      </span>
    </li>
    """
  end

  defp to_do_item(%{item: %{key: :check}} = assigns) do
    ~H"""
    <li id={"to-do-check-#{@item.checklist.id}"} class="py-3">
      <.a navigate={~p"/teams/#{@team}/checks?view=yours"} class="font-semibold">{@item.checklist.name} is due for {Format.count(
        length(@item.items),
        one: "%d item",
        many: "%d items"
      )}</.a>
      <span class="hint block">{Web.CheckText.covers(@item.items)}</span>
    </li>
    """
  end

  defp to_do_item(%{item: %{key: :card}} = assigns) do
    ~H"""
    <li id="to-do-card" class="py-3">
      <%!-- The card's page has Apple's and Google's badges, and a QR code on a computer. --%>
      <.a
        :if={Web.Components.WalletBadges.any?()}
        id="to-do-add-to-wallet"
        href={Web.CardLinks.path(@item.card)}
        class="font-semibold"
      >Add ID card to Wallet</.a>
      <strong :if={!Web.Components.WalletBadges.any?()} class="block">Add ID card to Wallet</strong>
      <span class="hint block">Show it at the door. Anyone can verify it.</span>
    </li>
    """
  end

  # With certificates on (#493), the link opens the form for the qualification.
  defp to_do_item(%{item: %{key: :qualification}} = assigns) do
    assigns = assign(assigns, :certificates?, Team.certificates?(assigns.team))

    ~H"""
    <li id={"to-do-qualification-#{@item.award.qualification_id}"} class="py-3">
      <.a
        navigate={
          if @certificates?,
            do: ~p"/teams/#{@team}/certificates/new?#{[qualification: @item.award.qualification_id]}",
            else: ~p"/teams/#{@team}/me"
        }
        class="font-semibold"
      >Your {@item.award.qualification.title} {expires_in(@item.days)}</.a>
      <span :if={@certificates?} class="hint block">Renewed it? Add the new certificate.</span>
      <span :if={!@certificates?} class="hint block">
        Renewed it? Give the new certificate to a team admin.
      </span>
    </li>
    """
  end

  defp to_do_item(%{item: %{key: :declined_certificates}} = assigns) do
    ~H"""
    <li id="to-do-declined-certificates" class="py-3">
      <.a
        navigate={~p"/teams/#{@team}/me"}
        class="font-semibold"
      >{Format.count(length(@item.certificates),
        one: "Your certificate was declined",
        many: "%d of your certificates were declined"
      )}</.a>
      <span class="hint block">{declined_certificate_hint(@item.certificates)}</span>
    </li>
    """
  end

  defp to_do_item(%{item: %{key: :add_photo}} = assigns) do
    ~H"""
    <li id="to-do-add-photo" class="py-3">
      <.a navigate={Web.MePhotoLive.path(@team)} class="font-semibold">Add your photo</.a>
      <span class="hint block">
        {if @team.id_cards_enabled,
          do: "It goes on your ID card once a team admin accepts it.",
          else: "It becomes your photo once a team admin accepts it."}
      </span>
    </li>
    """
  end

  defp to_do_item(%{item: %{key: :photo_ask}} = assigns) do
    ~H"""
    <li id="to-do-photo-ask" class="py-3">
      <.a
        navigate={Web.MePhotoLive.path(@team)}
        class="font-semibold"
      >{if @team.id_cards_enabled, do: "Add a photo for your ID card", else: "Add a photo"}</.a>
      <span class="hint block">{@item.asked_by} asked.</span>
    </li>
    """
  end

  defp to_do_item(%{item: %{key: :declined_photo}} = assigns) do
    assigns =
      assign(assigns,
        message:
          Web.MemberPhoto.decline_message(assigns.item.photo, assigns.team, DateTime.utc_now())
      )

    ~H"""
    <li id="to-do-declined-photo" class="py-3">
      <.a
        navigate={Web.MePhotoLive.path(@team)}
        class="font-semibold"
      >Your photo was declined</.a>
      <span class="hint block">{if @message, do: "#{@message} Add another.", else: "Add another."}</span>
    </li>
    """
  end

  defp to_do_item(%{item: %{key: :declined_safety_reports}} = assigns) do
    ~H"""
    <li id="to-do-declined-safety-reports" class="py-3">
      <.a navigate={declined_safety_reports_path(@team, @item.safety_reports)} class="font-semibold">{Format.count(
        length(@item.safety_reports),
        one: "Your safety report was declined",
        many: "%d of your safety reports were declined"
      )}</.a>
      <span class="hint block">
        {if length(@item.safety_reports) == 1,
          do: "Read the reason on the report.",
          else: "Read the reason on each report."}
      </span>
    </li>
    """
  end

  defp to_do_item(%{item: %{key: :declined_chores}} = assigns) do
    ~H"""
    <li id="to-do-declined-chores" class="py-3">
      <.a
        navigate={Web.ChoreCollectionLive.view_path(@team, :yours)}
        class="font-semibold"
      >{Format.count(length(@item.chores),
        one: "Your chore was declined",
        many: "%d of your chores were declined"
      )}</.a>
      <span class="hint block">{declined_hint(@item.chores)}</span>
    </li>
    """
  end

  defp to_do_item(%{item: %{key: :travel}} = assigns) do
    ~H"""
    <li id={"to-do-travel-#{@item.activity.id}"} class="py-3">
      <.a
        navigate={~p"/teams/#{@team}/activities/#{@item.activity.id}"}
        class="font-semibold"
      >{if @item.trips == [], do: "Set", else: "Confirm"} your travel for {@item.activity.title}</.a>
      <span class="hint block">{travel_hint(@item)}</span>
    </li>
    """
  end

  defp travel_hint(%{trips: [], unset: _rows}),
    do: "Not set yet. Set it before the activity is published."

  defp travel_hint(%{trips: [trip], unset: []}),
    do: "#{ActivityTravel.trip_sentence(trip)}. Change it before the activity is published."

  defp travel_hint(%{trips: trips, unset: unset}),
    do:
      "#{Format.count(length(trips) + length(unset), one: "%d trip", many: "%d trips")}. Change them before the activity is published."

  defp declined_safety_reports_path(team, [report]),
    do: ~p"/teams/#{team}/safety-reports/#{report.id}"

  defp declined_safety_reports_path(team, _reports),
    do: Web.SafetyReportCollectionLive.view_path(team, :yours)

  defp declined_hint([chore]),
    do:
      "#{chore.description}, #{Format.date_short(chore.date)}. Read why, then delete it or log it again."

  defp declined_hint(_chores), do: "Read why, then delete them or log them again."

  defp declined_certificate_hint([certificate]),
    do: "#{Web.CertificateText.title(certificate)}. Read why, then delete it or send it again."

  defp declined_certificate_hint(_certificates),
    do: "Read why, then delete them or send them again."

  attr :team, :map, required: true
  attr :charts, :map, required: true, doc: "TeamDashboardViewData.chart_reports/3's"
  attr :map, :map, default: nil
  attr :team_admin?, :boolean, required: true

  # Each stat and chart opens its built-in report for team admins; members keep links to
  # the lists, since reports are for team admins.
  defp pulse(assigns) do
    ~H"""
    <div id="team-pulse">
      <div class="chart-stats">
        <.report_stat
          id="stat-activities"
          chart={@charts["activities-this-year"].chart}
          label={@charts["activities-this-year"].report.name}
          href={
            report_path(@team, "activities-this-year", @team_admin?) ||
              ~p"/teams/#{@team}/activities?when=past&sort=date-"
          }
        />
        <.report_stat
          id="stat-incidents"
          series={:incident}
          chart={@charts["incidents-this-year"].chart}
          label={@charts["incidents-this-year"].report.name}
          href={report_path(@team, "incidents-this-year", @team_admin?)}
        />
        <.report_stat
          id="stat-hours"
          chart={@charts["member-hours-this-year"].chart}
          label={@charts["member-hours-this-year"].report.name}
          href={report_path(@team, "member-hours-this-year", @team_admin?)}
        />
        <.report_stat
          id="stat-members"
          chart={@charts["current-members"].chart}
          href={report_path(@team, "current-members", @team_admin?) || ~p"/teams/#{@team}/members"}
        />
      </div>
      <div class="card-grid">
        <section class="card span-7">
          <header>
            <h2 class="chart-title">
              <.chart_title team={@team} slug="activities-by-month" team_admin?={@team_admin?}>
                Activities by month
              </.chart_title>
            </h2>
            <.a navigate={~p"/teams/#{@team}/activities?when=past&sort=date-"}>All activities</.a>
          </header>
          <p class="chart-caption">The last 12 months</p>
          <.column_chart
            id="activities-by-month"
            columns={@charts["activities-by-month"].chart.data.columns}
            series={@charts["activities-by-month"].chart.data.series}
            caption="Activities by month"
          />
        </section>
        <section class="card span-5">
          <header>
            <h2 class="chart-title">
              <.chart_title team={@team} slug="where-the-team-went" team_admin?={@team_admin?}>
                Where the team went
              </.chart_title>
            </h2>
          </header>
          <p :if={@map} class="chart-caption">
            The last 12 months. Large dots are the last 30 days.
          </p>
          <.activity_map
            :if={@map}
            id="activity-map"
            map={@map}
            label="Map of activities in the last 12 months"
            overlay={false}
          />
          <p :if={!@map} id="activity-map" class="chart-caption">
            No activities with a place in the last 12 months.
          </p>
        </section>
        <section class="card">
          <header>
            <h2 class="chart-title">
              <.chart_title team={@team} slug="every-day-out" team_admin?={@team_admin?}>
                Every day out
              </.chart_title>
            </h2>
          </header>
          <p class="chart-caption">The last 12 months</p>
          <.calendar id="activity-calendar" days={@charts["every-day-out"].chart.data.days} />
        </section>
      </div>
    </div>
    """
  end

  attr :team, :map, required: true
  attr :slug, :string, required: true
  attr :team_admin?, :boolean, required: true
  slot :inner_block, required: true

  defp chart_title(assigns) do
    ~H"""
    <.link
      :if={@team_admin?}
      id={"chart-title-#{@slug}"}
      navigate={~p"/teams/#{@team}/reports/#{@slug}"}
    >{render_slot(@inner_block)}</.link><span :if={!@team_admin?}>{render_slot(@inner_block)}</span>
    """
  end

  defp report_path(team, slug, true), do: ~p"/teams/#{team}/reports/#{slug}"
  defp report_path(_team, _slug, false), do: nil

  # The refresh's own progress, such as "Members: 120/480 (25%)", after the slow thing.
  defp refreshing_text("Refreshing"), do: "Refreshing…"
  defp refreshing_text(stage), do: "Refreshing… #{stage}"

  # Progress messages arrive at every stage of a full refresh; the page recounts once the
  # refresh or sync is done, not at each stage.
  def handle_info({:team_refreshed, team_id}, socket) do
    updated_team = Team.get!(team_id)
    socket = assign(socket, current_team: updated_team)

    if Team.refresh_state(updated_team.d4h_refresh_result) == :refreshing do
      view_data = %{socket.assigns.view_data | refresh_result: updated_team.d4h_refresh_result}
      {:noreply, assign(socket, view_data: view_data)}
    else
      {:noreply, assign_page(socket, updated_team)}
    end
  end

  # The charts wait for the sync.
  def handle_info({:activity_changed, _id}, socket), do: {:noreply, reload_soon(socket)}
  def handle_info(:to_do_changed, socket), do: {:noreply, reload_soon(socket)}

  # The sync's {:team_refreshed, team_id} reloads the whole page.
  def handle_info({:synced, _lists}, socket), do: {:noreply, socket}
  def handle_info({:item_files_changed, _item, _model}, socket), do: {:noreply, socket}

  def handle_info(:reload_dashboard, socket) do
    socket = assign(socket, reload_pending?: false)
    {:noreply, assign_top_half(socket, socket.assigns.current_team)}
  end

  def handle_info({:replied, _attendance}, socket), do: {:noreply, assign_replies(socket)}

  def handle_info({:reply_failed, text}, socket), do: {:noreply, put_flash(socket, :error, text)}

  # A second refresh while one runs does nothing; the button is disabled, but a page open
  # in 2 tabs can still send one. Only team admins send it: Web.UserAuth drops a member's.
  def handle_event("refresh", _params, socket) do
    if refreshing?(socket.assigns.view_data),
      do: {:noreply, socket},
      else: start_refresh(socket)
  end

  # Snooze and Show again, team admins only: Web.UserAuth drops a member's. The dialog's
  # choice is how long.
  def handle_event("snooze", %{"key" => key, "choice" => choice}, socket) do
    %{current_team: team, current_user: user} = socket.assigns
    period = Enum.find(SnoozeAttentionItem.periods(), &(Atom.to_string(&1) == choice))

    case SnoozeAttentionItem.call(team, user, key, period) do
      {:ok, _snooze} ->
        {:noreply, assign_top_half(socket, team)}

      {:error, :not_found} ->
        {:noreply,
         socket
         |> put_flash(:error, "That item is no longer on Needs attention.")
         |> assign_top_half(team)}
    end
  end

  # "+2 more" on Needs attention, which only team admins see.
  def handle_event("show_more_attention", _params, socket),
    do: {:noreply, assign(socket, show_more_attention?: true)}

  def handle_event("show_again", %{"key" => key}, socket) do
    team = socket.assigns.current_team
    :ok = SnoozeAttentionItem.show_again(team, key)
    {:noreply, assign_top_half(socket, team)}
  end

  @reload_after Application.compile_env(:sarduty, [__MODULE__, :reload_after_ms], 1000)

  defp reload_soon(%{assigns: %{reload_pending?: true}} = socket), do: socket

  defp reload_soon(socket) do
    Process.send_after(self(), :reload_dashboard, @reload_after)
    assign(socket, reload_pending?: true)
  end

  defp start_refresh(socket) do
    RefreshTeamDataWorker.enqueue(socket.assigns.current_team)

    view_data = %{socket.assigns.view_data | refresh_result: "Refreshing"}

    {:noreply, assign(socket, view_data: view_data)}
  end

  defp refreshing?(view_data), do: Team.refresh_state(view_data.refresh_result) == :refreshing

  # Good through its expiry day (#1058), so 0 days is today.
  defp expires_in(0), do: "expires today"
  defp expires_in(days), do: "expires in #{Format.days(days)}"
end
