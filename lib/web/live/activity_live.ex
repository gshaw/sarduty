defmodule Web.ActivityLive do
  use Web, {:live_view_app_layout, access: :team, view_events: ["files-choices"]}

  import Web.Components.ActivityMap
  import Web.Components.ChangeHistory
  import Web.Components.CopyButton
  import Web.Components.CustomFields
  import Web.Components.ActivityPanel
  import Web.Components.Files
  import Web.Components.OpenInMaps

  alias App.Adapter.D4H
  alias App.Model.Activity
  alias App.Model.Attendance
  alias App.Model.AttendanceScan
  alias App.Model.Coordinate
  alias App.Model.CustomField
  alias App.Model.EquipmentUsage
  alias App.Model.Member
  alias App.Model.RecordFile
  alias App.Model.Reminder
  alias App.Model.SafetyReport
  alias App.Model.Standing
  alias App.Model.Team
  alias App.Model.Trip
  alias App.Operation.AddFiles
  alias App.Operation.DeleteActivity
  alias App.Operation.PublishActivity
  alias App.Operation.SaveSafetyReport
  alias App.Repo
  alias App.ViewData.ActivityForms
  alias App.ViewData.ActivityMembers
  alias App.ViewData.ActivityReminders
  alias App.ViewData.ActivityTravel
  alias App.ViewData.ChangeHistory
  alias App.ViewData.FilesTab
  alias Web.Components.ActivityMap
  alias Web.Components.Reply
  alias Web.Components.ReplyControl
  alias Web.Components.TravelCheck
  alias Web.Components.TravelTab
  alias Web.PublishDialog
  alias Web.SafetyReportText

  def mount(_params, _session, socket) do
    if connected?(socket),
      do: Phoenix.PubSub.subscribe(App.PubSub, Team.topic(socket.assigns.current_team.id))

    {:ok, assign(socket, reload_pending?: false, publish_question: nil, publishing?: false)}
  end

  # Members open it too (#406): the same activity, facts, and people a team admin sees.
  # Under the title, everyone gets the counts, and a member it invites gets their reply
  # until the start (#444). Then tabs, above both columns: Overview has the tags, map,
  # and description; Members, Web.ActivityMembersLive's, lists who is invited and how
  # they replied, and their attendance from the start (#766); Travel
  # (#230), for team admins from the start, next to Members since it's the next job;
  # Equipment what was used; Fields its D4H custom fields, when it has any or a team
  # admin can fill one in, with Change fields (#705); Forms, an organization's forms on
  # it (#1018); Files, its photos and documents (#1184), while the team has Files, where
  # whoever may add them adds them in place (Web.Components.FilesTab); and History. Forms
  # and History are for team admins. The facts and Actions sit beside every tab, but a
  # phone shows them on Overview only, so the other tabs start with their own content.
  # Team admins also get Take attendance, Actions, and the links to member and equipment
  # pages. A member never gets an activity D4H has deleted; a team admin sees it under a
  # banner.
  def handle_params(params, _uri, socket) do
    socket = assign(socket, page_params: params)

    if files_choice?(socket, params),
      do: {:noreply, load_files(socket, :files, params)},
      else: {:noreply, load_page(socket, params)}
  end

  # Reloading the whole activity page on every Files sort or filter click was slow.
  defp files_choice?(%{assigns: %{live_action: :files, tab: :files} = assigns}, params),
    do: to_string(assigns.activity.id) == params["id"]

  defp files_choice?(_socket, _params), do: false

  defp load_page(socket, params) do
    %{current_team: team, team_admin?: team_admin?} = socket.assigns
    activity = fetch_activity(team, params["id"])

    %{travel?: travel?, files?: files?} = features = features(team, activity)
    opens!(activity, features, team_admin?, socket.assigns.live_action)
    # The Forms and History tabs are Web.ActivityFormsLive's and Web.ActivityHistoryLive's
    # routes, for team admins only.
    tab = tab(socket.assigns.live_action)

    now = DateTime.utc_now()

    socket
    |> assign(
      page_title: page_title(activity, tab),
      activity: activity,
      travel?: travel?,
      files?: files?,
      tab: tab,
      entries: history(tab, team, activity),
      now: now,
      coming?: not Activity.started?(activity, now),
      hours_tags: Activity.hours_tags(team),
      usages: EquipmentUsage.for_activity(activity),
      map: build_map(activity),
      replier: Reply.replier(socket.assigns, now)
    )
    |> assign_files(params)
    |> assign_fields()
    |> assign_forms()
    |> assign_safety_reports()
    |> assign_people()
  end

  # Files (#1184): Overview's photos, and the Files tab's choices and files.
  # Each viewer gets only the files they see (RecordFile.visible/2).
  defp assign_files(%{assigns: %{files?: false}} = socket, _params),
    do: assign(socket, files: [], files_checking: [], may_add_files?: false)

  defp assign_files(socket, params) do
    %{current_team: team, activity: activity, team_admin?: team_admin?} = socket.assigns

    socket
    |> assign(may_add_files?: AddFiles.may_add?(team, activity, %{team_admin?: team_admin?}))
    |> load_files(socket.assigns.tab, params)
  end

  defp load_files(socket, :overview, _params) do
    %{activity: activity, team_admin?: team_admin?, current_user: user} = socket.assigns

    assign(socket,
      files: RecordFile.for_activity(activity, %{team_admin?: team_admin?}),
      files_checking: RecordFile.checking_on(activity, user)
    )
  end

  defp load_files(socket, :files, params) do
    %{activity: activity, team_admin?: team_admin?, current_team: team, now: now} =
      socket.assigns

    files =
      RecordFile.checking_on(activity, socket.assigns.current_user) ++
        RecordFile.for_activity(activity, %{team_admin?: team_admin?})

    socket
    |> assign(files: files, files_checking: [], files_added_by: added_by(files, team, now))
    |> show_files(params)
  end

  defp load_files(socket, _tab, _params), do: assign(socket, files: [], files_checking: [])

  defp show_files(socket, params) do
    %{files: files, files_added_by: added_by, team_admin?: team_admin?} = socket.assigns
    options = FilesTab.options(params, team_admin?)

    assign(socket,
      files_options: options,
      files_shown: FilesTab.shown(files, options, %{by: &added_by[&1.id]})
    )
  end

  # The Forms tab (#1018): an organization's forms it shows on, for team admins only
  # (#950), each with its state (#970). The tab counts the out-of-date ones.
  defp assign_forms(%{assigns: %{team_admin?: false}} = socket),
    do: assign(socket, form_rows: [], forms_out_of_date: 0)

  defp assign_forms(socket) do
    %{current_team: team, activity: activity, now: now} = socket.assigns
    rows = ActivityForms.list(team, activity, ActivityForms.on(team, activity, now), now)
    assign(socket, form_rows: rows, forms_out_of_date: ActivityForms.out_of_date(rows))
  end

  # Reports hold injuries and illness, so only team admins see the activity's (#841 pick 6).
  defp assign_safety_reports(socket) do
    %{current_team: team, team_admin?: team_admin?, activity: activity} = socket.assigns
    on? = Team.safety_reports?(team)
    reports = if on? and team_admin?, do: SafetyReport.get_all_for_activity(activity), else: []

    writer =
      on? &&
        SaveSafetyReport.writer(
          team,
          socket.assigns.current_member,
          team_admin?,
          socket.assigns.current_user
        )

    assign(socket,
      safety_reports: reports,
      safety_titles: if(reports != [], do: SafetyReport.titles(team), else: nil),
      write_safety_report?: writer not in [nil, false] and is_nil(activity.deleted_at)
    )
  end

  defp features(team, activity),
    do: %{
      travel?: Activity.travel?(team, activity),
      files?: RecordFile.on?(team) and Activity.takes_files?(activity)
    }

  # A member never gets a deleted activity. Travel is a feature, on incidents only, and
  # Files a feature, on an activity that takes files.
  defp opens!(activity, features, team_admin?, action) do
    if activity.deleted_at && !team_admin?, do: raise(Web.Status.NotFound)
    if action == :travel && !features.travel?, do: raise(Web.Status.NotFound)
    if action == :files && !features.files?, do: raise(Web.Status.NotFound)
    :ok
  end

  @tabs [:overview, :members, :travel, :equipment, :fields, :forms, :files, :history]

  defp history(:history, team, activity), do: ChangeHistory.for_activity(team, activity)
  defp history(_tab, _team, _activity), do: []

  # Any other live action is a step of the Members tab (Web.ActivityMembersLive).
  defp tab(action) when action in @tabs, do: action
  defp tab(_step), do: :members

  defp page_title(activity, :overview), do: activity.title
  defp page_title(activity, :members), do: "#{activity.title} · Members"
  defp page_title(activity, :travel), do: "#{activity.title} · Travel"
  defp page_title(activity, :equipment), do: "#{activity.title} · Equipment"
  defp page_title(activity, :fields), do: "#{activity.title} · Fields"
  defp page_title(activity, :forms), do: "#{activity.title} · Forms"
  defp page_title(activity, :files), do: "#{activity.title} · Files"
  defp page_title(activity, :history), do: "#{activity.title} · History"

  @doc """
  Who is invited and how they replied, with the counts, reminders, and Travel's badge:
  again after a reply, or a change on the Members tab.
  """
  def assign_people(socket) do
    %{activity: activity, replier: replier, current_team: team, now: now} = socket.assigns
    members = ActivityMembers.load(activity)
    team_admin? = socket.assigns.team_admin?
    attendances = ActivityMembers.only(members, "attending")

    socket
    |> assign(
      members: members,
      standings:
        Standing.visible_by_member(team, Enum.map(members, & &1.member), now, team_admin?),
      counts: ActivityMembers.counts(members),
      not_sent: AttendanceScan.not_sent_counts(activity, now),
      invitation: replier && Attendance.invitation(activity, replier),
      your_travel?:
        socket.assigns.travel? and
          your_travel?(activity, replier, socket.assigns.coming?, attendances)
    )
    |> assign_reminders(members)
    |> assign_actions()
    |> assign_travel()
  end

  # The Travel tab's badge counts the attended rows with no trip (#230), from the finish,
  # when members are home, until it's published and travel can't change.
  defp assign_travel(socket) do
    %{activity: activity, team_admin?: team_admin?, now: now} = socket.assigns
    count? = socket.assigns.travel? and team_admin? and Activity.finished_draft?(activity, now)

    assign(socket,
      travel_not_set: if(count?, do: ActivityTravel.counts(activity, now).not_set, else: 0)
    )
  end

  # Whether the panel shows the member's travel (#230): after the start, once a team
  # admin set some for them, or while it's open to them to set. TravelCheck shows which.
  defp your_travel?(_activity, nil, _coming?, _attendances), do: false
  defp your_travel?(_activity, _member, true, _attendances), do: false

  defp your_travel?(%Activity{deleted_at: %DateTime{}}, _member, _coming?, _attendances),
    do: false

  defp your_travel?(activity, member, _coming?, attendances) do
    attended? = Enum.any?(attendances, &(&1.member.id == member.id))
    (attended? and not Activity.locked?(activity)) or Trip.for_member(activity, member) != %{}
  end

  # Delete is an Actions link that opens the confirm dialog (docs/urls.md), for a Records
  # team's admins: D4H does not let SAR Duty delete activities. Send attendance shows once
  # someone has scanned (#766).
  defp assign_actions(socket) do
    %{activity: activity, current_team: team, team_admin?: team_admin?, now: now} =
      socket.assigns

    delete? = team_admin? and D4H.records?(team) and !activity.deleted_at

    assign(socket,
      delete_confirm: delete? && Web.DeleteConfirm.activity(team, activity, now),
      send_attendance?: team_admin? and AttendanceScan.any?(activity)
    )
  end

  def handle_event("files-choices", %{"files" => choices} = params, socket) do
    %{current_team: team, activity: activity, files_options: options} = socket.assigns

    changes = FilesTab.changes(choices, params["_target"])

    {:noreply,
     push_patch(socket, to: tab_path(team, on(activity), FilesTab.query(options, changes)))}
  end

  def handle_event("delete", _params, %{assigns: %{delete_confirm: false}} = socket),
    do: {:noreply, socket}

  def handle_event("delete", _params, socket) do
    %{current_team: team, current_user: user, activity: activity} = socket.assigns

    case DeleteActivity.call(team, activity, user, DateTime.utc_now()) do
      {:ok, _activity} ->
        socket =
          socket
          |> put_flash(:info, "Deleted #{activity.title}.")
          |> push_navigate(to: ~p"/teams/#{team}/activities")

        {:noreply, socket}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}
    end
  end

  # Publish activity asks from the activity as it is now, and publishing checks again.
  def handle_event("publish", _params, socket) do
    team = socket.assigns.current_team
    activity = fetch_activity(team, socket.assigns.activity.id)
    now = DateTime.utc_now()

    case PublishActivity.check(team, activity, now) do
      :ok -> {:noreply, assign(socket, publish_question: PublishDialog.ask(team, activity, now))}
      stop -> {:noreply, not_published(socket, stop)}
    end
  end

  def handle_event("publish-cancel", _params, socket),
    do: {:noreply, assign(socket, publish_question: nil)}

  # Sends from a message, so the page says Publishing… and can't send twice meanwhile.
  def handle_event("publish-confirmed", _params, socket) do
    send(self(), :publish)
    {:noreply, assign(socket, publish_question: nil, publishing?: true)}
  end

  def handle_event("unpublish", _params, socket) do
    %{current_team: team, current_user: user, activity: activity} = socket.assigns

    case PublishActivity.unpublish(team, activity, user, DateTime.utc_now()) do
      {:ok, saved} -> {:noreply, published(socket, "Unpublished #{saved.title}.")}
      stop -> {:noreply, not_published(socket, stop)}
    end
  end

  # The message reaches the tab's own LiveView, whose reload keeps its state.
  defp published(socket, text) do
    send(self(), :reload_activity)
    socket |> assign(publish_question: nil) |> put_flash(:info, text)
  end

  defp not_published(socket, {:missing, _fields} = question),
    do: assign(socket, publish_question: question)

  # What stopped it may be news to this page, such as someone else publishing first.
  defp not_published(socket, {:error, text}) do
    send(self(), :reload_activity)
    socket |> assign(publish_question: nil) |> put_flash(:error, text)
  end

  # Reminders a team admin sends (#444): each member's latest and the last batch. They
  # send them from the Members tab (#895).
  defp assign_reminders(socket, members) do
    %{activity: activity, current_team: team, now: now} = socket.assigns
    reminders = Reminder.for_activity(activity)
    batch = ActivityReminders.last_batch(reminders, members)

    assign(socket,
      reminded: ActivityReminders.latest(reminders),
      batch: batch,
      batch_sender: batch && Member.name_for_user(team, batch.sent_by_user, now)
    )
  end

  def handle_info({:replied, _attendance}, socket), do: {:noreply, assign_people(socket)}

  def handle_info(:publish, socket) do
    %{current_team: team, current_user: user, activity: activity} = socket.assigns
    socket = assign(socket, publishing?: false)

    case PublishActivity.publish(team, activity, user, DateTime.utc_now()) do
      {:ok, saved} -> {:noreply, published(socket, "Published #{saved.title}.")}
      stop -> {:noreply, not_published(socket, stop)}
    end
  end

  # A burst of scans or replies is one reload, a second after the first (#1183).
  def handle_info({:activity_changed, id}, %{assigns: %{activity: %{id: id}}} = socket),
    do: {:noreply, reload_soon(socket)}

  def handle_info({:activity_changed, _other_activity}, socket), do: {:noreply, socket}
  def handle_info({:item_files_changed, _item, _model}, socket), do: {:noreply, socket}

  # The Dashboard's news, on the same team topic.
  def handle_info({:team_refreshed, _id}, socket), do: {:noreply, socket}
  def handle_info(:to_do_changed, socket), do: {:noreply, socket}

  def handle_info({:synced, lists}, socket) do
    if Activity.synced?(lists),
      do: {:noreply, reload_soon(socket)},
      else: {:noreply, socket}
  end

  def handle_info(:reload_activity, socket),
    do: {:noreply, socket |> assign(reload_pending?: false) |> reload()}

  def handle_info({:reply_failed, text}, socket), do: {:noreply, put_flash(socket, :error, text)}

  # Web.Components.FilesTab's: what it refused or left out, and a batch it added.
  def handle_info({:files_flash, kind, text}, socket),
    do: {:noreply, put_flash(socket, kind, text)}

  def handle_info(:files_added, socket),
    do: {:noreply, load_files(socket, socket.assigns.tab, socket.assigns.page_params)}

  # The Travel tab and Your travel show the same rows, so a save in one reloads the other,
  # and the tab's badge counts again.
  def handle_info({:travel_flash, kind, text}, socket) do
    if socket.assigns.your_travel?,
      do: send_update(TravelCheck, id: "activity-your-travel")

    {:noreply, socket |> put_flash(kind, text) |> assign_travel()}
  end

  def handle_info({:travel_checked, text}, socket) do
    if socket.assigns.tab == :travel,
      do: send_update(TravelTab, id: "activity-travel-tab", reload: true)

    {:noreply, socket |> put_flash(:info, text) |> assign_travel()}
  end

  def handle_info({:travel_failed, text}, socket), do: {:noreply, put_flash(socket, :error, text)}

  # Swoosh's test adapter tells each process a reminder came from, this one included.
  def handle_info({:email, _email}, socket), do: {:noreply, socket}

  @reload_after Application.compile_env(:sarduty, [__MODULE__, :reload_after_ms], 1000)

  defp reload_soon(%{assigns: %{reload_pending?: true}} = socket), do: socket

  defp reload_soon(socket) do
    Process.send_after(self(), :reload_activity, @reload_after)
    assign(socket, reload_pending?: true)
  end

  # TravelTab loads its rows only on its first update.
  defp reload(socket) do
    socket = load_page(socket, socket.assigns.page_params)

    if socket.assigns.tab == :travel,
      do: send_update(TravelTab, id: "activity-travel-tab", reload: true)

    socket
  rescue
    Web.Status.NotFound ->
      socket
      |> put_flash(:info, "This activity was deleted.")
      |> push_navigate(to: ~p"/teams/#{socket.assigns.current_team}/activities")
  end

  @kinds %{"incident" => :incident, "exercise" => :exercise, "event" => :event}

  # One dot on the same light and dark map as the dashboard. Zoom 10 shows the town around it.
  defp build_map(activity) do
    case Coordinate.build(activity.coordinate) do
      {lat, lng} when {lat, lng} != {0.0, 0.0} ->
        point = %{
          lat: lat,
          lng: lng,
          kind: Map.get(@kinds, activity.activity_kind, :event),
          recent: true,
          tip: activity.title
        }

        ActivityMap.build([point], {960, 540}, max_zoom: 10.0)

      _none ->
        nil
    end
  end

  # The activity's D4H custom fields (#681). RESTRICTED ones show to team admins only,
  # and so do required ones left empty, on a draft incident, where they stop D4H
  # publishing it (Activity.flag_missing_fields?/1).
  # The Fields tab: the rows the viewer sees, how many of them D4H needs to publish, for
  # the count over the missing ones, and whether a team admin can change them (#705).
  defp assign_fields(socket) do
    %{current_team: team, team_admin?: team_admin?, activity: activity} = socket.assigns
    fields = CustomField.get_all(team.id, activity.activity_kind)

    assign(socket,
      field_rows: field_rows(team, activity, fields, team_admin?),
      required_fields: Enum.count(fields, &(&1.required and (team_admin? or not &1.restricted))),
      change_fields?: team_admin? and fields != [] and is_nil(activity.deleted_at),
      fields_locked?: Activity.locked?(activity)
    )
  end

  defp field_rows(team, activity, fields, team_admin?) do
    fields
    |> CustomField.rows(activity.custom_values, team.timezone,
      restricted: team_admin?,
      missing: team_admin? and Activity.flag_missing_fields?(activity)
    )
  end

  # The required fields left empty, for the Fields tab's count, from the finish until it's
  # published, as Travel's; or nil when there are none.
  defp missing_count(rows, activity, now) do
    case Activity.finished_draft?(activity, now) and Enum.count(rows, & &1.missing?) do
      false -> nil
      0 -> nil
      count -> count
    end
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Activities" path={~p"/teams/#{@current_team}/activities"} />
      <:item label={"#{@activity.ref_id}"} />
    </.breadcrumbs>

    <h1 class="title">{@activity.title}</h1>
    <.banner
      :if={@activity.deleted_at}
      id="deleted-in-d4h"
      kind={:danger}
      title="Deleted"
    >
      <p>
        SAR Duty saw it was gone on {Service.Format.date_long(
          @activity.deleted_at,
          @activity.team.timezone
        )}.
      </p>
    </.banner>
    <.activity_panel
      id="activity-panel"
      activity={@activity}
      team={@activity.team}
      now={@now}
      counts={@counts}
      not_sent={@not_sent}
      state?={!@activity.deleted_at}
      take_attendance?={Activity.take_attendance?(@activity, @team_admin?, @now)}
    >
      <:reply :if={Reply.open?(@invitation, @activity, @now)}>
        <.live_component
          module={ReplyControl}
          id="activity-reply"
          team={@current_team}
          activity={@activity}
          member={@replier}
          invitation={@invitation}
          user={@current_user}
          viewing_as={@viewing_as}
        />
      </:reply>
      <%!-- After the start, the member's own part is their travel, where their reply was. --%>
      <:reply :if={@your_travel?}>
        <.live_component
          module={TravelCheck}
          id="activity-your-travel"
          team={@current_team}
          activity={@activity}
          member={@replier}
          user={@current_user}
          viewing_as={@viewing_as}
          now={@now}
        />
      </:reply>
    </.activity_panel>
    <%!-- Tabs above both columns. A phone shows the facts and Actions on Overview only:
         the facts, then the story, then Actions. --%>
    <.tabs label="Activity">
      <:tab
        navigate={~p"/teams/#{@activity.team}/activities/#{@activity.id}"}
        current={@tab == :overview}
      >
        Overview
      </:tab>
      <:tab
        navigate={~p"/teams/#{@activity.team}/activities/#{@activity.id}/members"}
        current={@tab == :members}
      >
        Members
      </:tab>
      <:tab
        :if={@travel? and @team_admin? and (!@coming? or @tab == :travel) and !@activity.deleted_at}
        navigate={~p"/teams/#{@activity.team}/activities/#{@activity.id}/travel"}
        current={@tab == :travel}
      >
        Travel<.badge :if={@travel_not_set > 0} kind={:warning}>{@travel_not_set}</.badge>
      </:tab>
      <:tab
        navigate={~p"/teams/#{@activity.team}/activities/#{@activity.id}/equipment"}
        current={@tab == :equipment}
      >
        Equipment
      </:tab>
      <:tab
        :if={@field_rows != [] or @tab == :fields or @change_fields?}
        navigate={~p"/teams/#{@activity.team}/activities/#{@activity.id}/fields"}
        current={@tab == :fields}
      >
        Fields<.badge
          :if={missing = missing_count(@field_rows, @activity, @now)}
          kind={:warning}
        >
          {missing}
        </.badge>
      </:tab>
      <:tab
        :if={@form_rows != [] or @tab == :forms}
        navigate={~p"/teams/#{@activity.team}/activities/#{@activity.id}/forms"}
        current={@tab == :forms}
      >
        Forms<.badge :if={@forms_out_of_date > 0} kind={:warning}>{@forms_out_of_date}</.badge>
      </:tab>
      <:tab
        :if={@files?}
        navigate={tab_path(@activity.team, on(@activity))}
        current={@tab == :files}
      >
        Files
      </:tab>
      <:tab
        :if={@team_admin?}
        navigate={~p"/teams/#{@activity.team}/activities/#{@activity.id}/history"}
        current={@tab == :history}
      >
        History
      </:tab>
    </.tabs>
    <div class={["activity-columns", @tab == :overview && "is-overview"]}>
      <aside id="activity-facts" class="activity-columns-facts">
        <.facts
          activity={@activity}
          maps_app={@current_user.maps_app}
          hours_tags={@hours_tags}
        />
      </aside>
      <main class="activity-columns-main">
        <.main_content
          :if={@tab == :overview}
          activity={@activity}
          hours_tags={@hours_tags}
          map={@map}
          files={@files}
          files_checking={length(@files_checking)}
        />
        <.live_component
          :if={@tab == :files}
          module={Web.Components.FilesTab}
          id="activity-files-tab"
          team={@current_team}
          record={@activity}
          who={%{user: @current_user, member: @replier, team_admin?: @team_admin?}}
          viewing_as={@viewing_as}
          may_add?={@may_add_files?}
          noun="activity"
          files={@files}
          shown={@files_shown}
          options={@files_options}
          added_by={@files_added_by}
          for_labels={nil}
        />
        <.live_component
          :if={@tab == :travel and !@coming? and !@activity.deleted_at}
          module={TravelTab}
          id="activity-travel-tab"
          team={@current_team}
          activity={@activity}
          user={@current_user}
          service={@service}
        />
        <p :if={@tab == :travel and @coming?} id="travel-not-started" class="hint">
          Travel opens when the activity starts.
        </p>
        <Web.ActivityMembersLive.members_tab
          :if={@tab == :members}
          activity={@activity}
          team={@current_team}
          members={@members}
          standings={@standings}
          started?={!@coming?}
          not_sent={@not_sent}
          now={@now}
          team_admin?={@team_admin?}
          reminded={@reminded}
          batch={@batch}
          batch_sender={@batch_sender}
          adding={Activity.adding(@activity, @team_admin?, @now)}
          selected={@selected}
          choice={@choice}
          retiring={@retiring}
          filter={@filter}
          groups={@groups}
          group_ids={@group_ids}
        />
        <.equipment_section
          :if={@tab == :equipment}
          activity={@activity}
          usages={@usages}
          team_admin?={@team_admin?}
        />
        <.custom_fields_table
          :if={@tab == :fields}
          id="activity-fields"
          rows={@field_rows}
          required={@required_fields}
          fields_path={@team_admin? && ~p"/teams/#{@current_team}/settings/fields"}
        />
        <p :if={@tab == :fields and @change_fields? and !@fields_locked?} class="action">
          <.a
            id="activity-fields-change"
            navigate={~p"/teams/#{@activity.team}/activities/#{@activity.id}/fields/edit"}
          >Change fields</.a>
        </p>
        <.forms_table
          :if={@tab == :forms}
          activity={@activity}
          rows={@form_rows}
          timezone={@current_team.timezone}
        />
        <.change_history
          :if={@tab == :history}
          id="activity-history"
          entries={@entries}
          timezone={@current_team.timezone}
        />
      </main>
      <aside id="activity-sidebar-end" class="activity-columns-end">
        <.sidebar_end
          activity={@activity}
          team_admin?={@team_admin?}
          adding={Activity.adding(@activity, @team_admin?, @now)}
          publishing={
            if @publishing?, do: :sending, else: Activity.publishing(@activity, @team_admin?, @now)
          }
          change_fields?={@change_fields? and !@fields_locked?}
          send_attendance?={@send_attendance?}
          delete_confirm={@delete_confirm}
          safety_reports={@safety_reports}
          safety_titles={@safety_titles}
          write_safety_report?={@write_safety_report?}
        />
      </aside>
    </div>
    <PublishDialog.publish_dialog
      :if={@publish_question}
      team={@current_team}
      activity={@activity}
      question={@publish_question}
    />
    """
  end

  attr :activity, :map, required: true
  attr :maps_app, :string, required: true

  # Place: the address, then the latitude and longitude, each on its line with a copy
  # button, and one map link: to the latitude and longitude when there are some, since they
  # pin the exact spot, otherwise to the address.
  defp place(assigns) do
    assigns = assign(assigns, pin: Activity.pin(assigns.activity))

    ~H"""
    <div :if={@activity.address || @pin}>
      <dt>Place</dt>
      <dd>
        <span :if={@activity.address} class="block">
          <.copy_button
            text={@activity.address}
            id="activity-copy-address"
            value={@activity.address}
            label="Copy address"
          />
        </span>
        <span :if={@pin} class="block">
          <.copy_button
            text={@activity.coordinate}
            id="activity-copy-coordinate"
            value={@activity.coordinate}
            label="Copy latitude and longitude"
          />
        </span>
        <.open_in_maps
          :if={@pin}
          id="activity-maps"
          app={@maps_app}
          coordinate={@pin}
          label={@activity.title}
        />
        <.open_in_maps
          :if={!@pin}
          id="activity-maps"
          app={@maps_app}
          address={@activity.address}
        />
      </dd>
    </div>
    """
  end

  attr :activity, :map, required: true
  attr :maps_app, :string, required: true
  attr :hours_tags, :map, required: true

  def facts(assigns) do
    ~H"""
    <dl>
      <dt>Kind</dt>
      <dd><.activity_badges activity={@activity} /></dd>

      <dt>Start</dt>
      <dd>
        {Service.Format.datetime_medium(@activity.started_at, @activity.team.timezone)}
        <p :if={!@activity.deleted_at} class="action mb-0">
          <.a
            id="activity-calendar"
            icon="calendar-plus"
            href={~p"/teams/#{@activity.team}/activities/#{@activity.id}/calendar"}
          >Add to calendar</.a>
        </p>
      </dd>
      <dt>Finish</dt>
      <dd>
        {Service.Format.datetime_medium(@activity.finished_at, @activity.team.timezone)}
      </dd>
      <dt>Duration</dt>
      <dd id="activity-duration">{format_activity_duration(@activity)}</dd>

      <div :if={@activity.enough_at}>
        <dt>Enough at</dt>
        <dd id="activity-enough-at">{@activity.enough_at}</dd>
      </div>
      <div :if={@activity.full_at}>
        <dt>Full at</dt>
        <dd id="activity-full-at">{@activity.full_at}</dd>
      </div>

      <div :if={hours_type = activity_hours_type(@activity, @hours_tags)}>
        <dt>Tax credit hours</dt>
        <dd>{hours_type}</dd>
      </div>

      <.place activity={@activity} maps_app={@maps_app} />
    </dl>
    """
  end

  defp add_equipment?(activity, team_admin?), do: team_admin? and !activity.deleted_at

  attr :activity, :map, required: true
  attr :team_admin?, :boolean, default: false
  attr :adding, :atom, default: nil, doc: "Activity.adding/3, for Add members"

  attr :publishing, :atom,
    default: nil,
    doc: "Activity.publishing/3, or :sending while Publish activity sends"

  attr :change_fields?, :boolean, default: false, doc: "whether its custom fields can change"
  attr :send_attendance?, :boolean, default: false, doc: "whether anyone has scanned"
  attr :delete_confirm, :any, default: false, doc: "Delete's confirm dialog, or false for none"
  attr :safety_reports, :list, default: [], doc: "its safety reports, for team admins"
  attr :safety_titles, :map, default: nil, doc: "SafetyReport.titles/1, with reports"
  attr :write_safety_report?, :boolean, default: false

  # Every record's sidebar ends the same way: Actions. Custom fields (#705) and an
  # organization's forms (#1018) are tabs. Add files (#1184) adds in place on the Files
  # tab, so it isn't an action (/styles/page-slots#actions).
  def sidebar_end(assigns) do
    # A team admin's actions read or write the activity in D4H, which no longer has a
    # deleted one. A Records team has no D4H to open.
    assigns =
      assign(assigns,
        admin_actions?: assigns.team_admin? and !assigns.activity.deleted_at,
        d4h?: !D4H.records?(assigns.activity.team)
      )

    ~H"""
    <dl>
      <div :if={@safety_reports != []}>
        <dt>Safety reports</dt>
        <dd>
          <ul id="activity-safety-reports" class="link-list">
            <li :for={report <- @safety_reports} id={"activity-safety-report-#{report.id}"}>
              <span class="with-badge">
                <.a navigate={~p"/teams/#{@activity.team}/safety-reports/#{report.id}"}>{SafetyReport.title(
                  report,
                  @safety_titles,
                  @activity.team.timezone
                )}</.a>
                <SafetyReportText.status_badge report={report} />
              </span>
            </li>
          </ul>
        </dd>
      </div>
      <dt :if={@admin_actions? or @d4h? or @write_safety_report?}>Actions</dt>
      <dd :if={@admin_actions? or @d4h? or @write_safety_report?}>
        <ul id="activity-actions" class="action-list">
          <li :if={@publishing == :publish}>
            <.a id="activity-publish" href="#" phx-click="publish">Publish activity</.a>
          </li>
          <li :if={@publishing == :sending}>
            <span id="activity-publishing" class="hint" role="status">Publishing…</span>
          </li>
          <li :if={@publishing == :unpublish}>
            <.a
              id="activity-unpublish"
              href="#"
              phx-click="unpublish"
              phx-disable-with="Unpublishing…"
            >Unpublish activity</.a>
          </li>
          <%!-- Publishing locks Change activity's form and Change fields', so both go. --%>
          <li :if={@admin_actions? and !Activity.locked?(@activity)}>
            <.a
              id="activity-edit"
              navigate={~p"/teams/#{@activity.team}/activities/#{@activity.id}/edit"}
            >Change activity</.a>
          </li>
          <li :if={@adding == :open}>
            <.a
              id="activity-actions-add-members"
              navigate={~p"/teams/#{@activity.team}/activities/#{@activity.id}/members/add"}
            >Add members</.a>
          </li>
          <li :if={add_equipment?(@activity, @team_admin?)}>
            <.a
              id="activity-actions-add-equipment"
              navigate={~p"/teams/#{@activity.team}/activities/#{@activity.id}/equipment/add"}
            >Add equipment</.a>
          </li>
          <li :if={@change_fields?}>
            <.a
              id="activity-actions-change-fields"
              navigate={~p"/teams/#{@activity.team}/activities/#{@activity.id}/fields/edit"}
            >Change fields</.a>
          </li>
          <%!-- D4H refuses tags on a published activity (#358). --%>
          <li :if={@admin_actions? and Activity.locked?(@activity)}>
            <div id="activity-tags-locked" class="hint">
              Published, so unpublish it to change its tags.
            </div>
          </li>
          <li :if={@admin_actions? and !Activity.locked?(@activity)}>
            <.a
              id="activity-change-tags"
              navigate={~p"/teams/#{@activity.team}/activities/#{@activity.id}/tags"}
            >Change tags</.a>
          </li>
          <li :if={@admin_actions?}>
            <.a
              id="activity-apply-template"
              navigate={~p"/teams/#{@activity.team}/activities/#{@activity.id}/templates"}
            >Apply a template</.a>
          </li>
          <%!-- It sends Take attendance's scans, so with none it has nothing to send (#766). --%>
          <li :if={@admin_actions? and @send_attendance?}>
            <.a
              id="activity-send-attendance"
              navigate={~p"/teams/#{@activity.team}/activities/#{@activity.id}/attendance"}
            >Send attendance</.a>
          </li>
          <li :if={@write_safety_report?}>
            <.a
              id="activity-write-safety-report"
              navigate={~p"/teams/#{@activity.team}/safety-reports/new?#{[activity: @activity.id]}"}
            >Write a safety report</.a>
          </li>
          <li :if={@d4h?}>
            <.a
              id="activity-d4h"
              external={true}
              href={D4H.activity_url(@activity.team, @activity)}
            >Open in {D4H.service_name(@activity.team)}</.a>
          </li>
          <li :if={@delete_confirm}>
            <.a
              id="activity-delete"
              href="#"
              phx-click="delete"
              phx-disable-with="Deleting…"
              {@delete_confirm}
            >Delete activity</.a>
          </li>
        </ul>
      </dd>
    </dl>
    """
  end

  attr :activity, :map, required: true
  attr :hours_tags, :map, required: true
  attr :map, :map, default: nil
  attr :files, :list, default: [], doc: "the files the viewer sees, newest first (#1184)"
  attr :files_checking, :integer, default: 0, doc: "the viewer's own still being checked"

  # Overview: the tags, the map, the activity's photos under it (#1184), and the
  # description.
  def main_content(assigns) do
    ~H"""
    <div>
      <div class="mb-4"><.activity_tags activity={@activity} hours_tags={@hours_tags} /></div>

      <div :if={@map} class="mb-4">
        <.activity_map id="activity-map" map={@map} label="Map of activity" />
      </div>

      <.overview_files
        id="activity-files"
        files={@files}
        checking={@files_checking}
        team={@activity.team}
        on={on(@activity)}
      />

      <div class="mb-4">
        <.markdown content={@activity.description} />
      </div>
    </div>
    """
  end

  attr :activity, :map, required: true
  attr :usages, :list, required: true
  attr :team_admin?, :boolean, default: false

  def equipment_section(assigns) do
    ~H"""
    <section id="activity-equipment">
      <.page_actions id="activity-equipment-actions">
        <:action
          :if={add_equipment?(@activity, @team_admin?)}
          id="activity-equipment-add"
          navigate={~p"/teams/#{@activity.team}/activities/#{@activity.id}/equipment/add"}
        >
          Add equipment
        </:action>
      </.page_actions>
      <.row_count count={length(@usages)} noun="items" id="activity-equipment-count" />
      <.table
        :if={@usages != []}
        id="activity-equipment-table"
        rows={@usages}
        row_id={&"usage-#{&1.id}"}
        class="table-striped w-fit"
      >
        <:col :let={usage} label="Item">
          <.item_cell item={usage.equipment_item} team={@activity.team} />
        </:col>
        <:col :let={usage} label="Type">{usage.equipment_item.kind}</:col>
        <:col :let={usage} label="Used" align="right" class="whitespace-nowrap">
          {Web.ActivityEquipmentLive.amount(usage)}
        </:col>
        <:col
          :let={usage}
          :if={@team_admin? and !@activity.deleted_at}
          label=""
          class="w-px whitespace-nowrap"
        >
          <.a
            :if={Web.ActivityEquipmentLive.changeable?(usage)}
            id={"activity-equipment-change-#{usage.id}"}
            navigate={
              ~p"/teams/#{@activity.team}/activities/#{@activity.id}/equipment/add?change=#{usage.id}"
            }
          >Change</.a>
        </:col>
      </.table>
      <p :if={@usages == []} class="hint">No equipment on this activity.</p>
    </section>
    """
  end

  @doc "Sends a page that calls D4H back to a deleted activity's page."
  def leave_deleted(socket, activity) do
    socket
    |> put_flash(
      :error,
      "This activity is deleted. Nothing can be sent to it."
    )
    |> push_navigate(to: ~p"/teams/#{socket.assigns.current_team}/activities/#{activity.id}")
  end

  def fetch_activity(team, activity_id) do
    team
    |> Activity.find!(activity_id)
    |> Activity.put_logged_minutes()
    |> Repo.preload(:team)
  end

  defp format_activity_duration(activity),
    do: activity |> Activity.duration_minutes() |> Service.Format.duration()

  attr :activity, :map, required: true
  attr :rows, :list, required: true, doc: "ActivityForms.list/4's"
  attr :timezone, :string, required: true

  # The Forms tab (#1018): each form, what it is for, its state, and its published PDF.
  defp forms_table(%{rows: []} = assigns) do
    ~H"""
    <p id="activity-forms-none" class="hint">No forms show on this activity.</p>
    """
  end

  defp forms_table(assigns) do
    ~H"""
    <.row_count count={length(@rows)} noun="forms" id="activity-forms-count" />
    <.table id="activity-forms" rows={@rows} row_id={&"activity-forms-#{&1.form.id}"}>
      <:col :let={row} label="Form">
        <.a
          id={"activity-form-#{row.form.id}"}
          navigate={~p"/teams/#{@activity.team}/activities/#{@activity.id}/forms/#{row.form.id}"}
        >{row.form.name}</.a>
        <div :if={row.form.about} class="hint">{row.form.about}</div>
      </:col>
      <:col :let={row} label="State" class="whitespace-nowrap">
        <.form_state id={"activity-form-#{row.form.id}-state"} row={row} timezone={@timezone} />
      </:col>
      <:col :let={row} label="PDF" class="w-px whitespace-nowrap">
        <.a
          :if={row.pdf}
          id={"activity-form-#{row.form.id}-pdf"}
          href={~p"/teams/#{@activity.team}/pdfs/#{row.pdf.id}"}
        >Download PDF</.a>
      </:col>
    </.table>
    """
  end

  attr :id, :string, required: true
  attr :row, :map, required: true
  attr :timezone, :string, required: true

  # A form's state on the activity (#970): only Out of date is amber, the one the tab
  # counts. A testing form only prints drafts.
  defp form_state(%{row: %{state: :out_of_date}} = assigns) do
    ~H"""
    <div id={@id}>
      <.badge kind={:warning}>Out of date</.badge>
      <div>Published {Service.Format.date_short(@row.pdf.inserted_at, @timezone)}</div>
    </div>
    """
  end

  defp form_state(%{row: %{state: :published}} = assigns) do
    ~H"""
    <div id={@id}>
      Published
      <div>{Service.Format.date_short(@row.pdf.inserted_at, @timezone)}</div>
    </div>
    """
  end

  defp form_state(%{row: %{state: :waiting}} = assigns) do
    ~H"""
    <div id={@id}>Waiting for {@row.waiting.name} to sign</div>
    """
  end

  defp form_state(assigns) do
    ~H"""
    <div id={@id} class="hint">{form_state_text(@row.state)}</div>
    """
  end

  defp form_state_text(:not_published), do: "Not published"
  defp form_state_text(:testing), do: "Testing"
end
