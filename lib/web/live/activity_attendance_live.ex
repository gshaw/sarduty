defmodule Web.ActivityAttendanceLive do
  use Web, :live_view_app_layout

  import Web.Components.Phone, only: [phone: 1]
  import Web.Components.YetToArrive

  alias App.Adapter.D4H
  alias App.Model.Activity
  alias App.Model.Attendance
  alias App.Model.AttendanceScan
  alias App.Model.NoShow
  alias App.Model.Standing
  alias App.Model.Team
  alias App.Operation.BuildAttendanceTimes
  alias App.Operation.BuildYetToArrive
  alias App.Operation.FollowUpNoShow
  alias App.Operation.SendAttendanceToD4H
  alias App.Repo

  # The team admin's side of taking attendance (#475): watch arrivals and departures come
  # in from the Take attendance page, with who recorded each, then review and send them to
  # D4H, and follow up no-shows.
  def mount(_params, _session, socket) do
    if connected?(socket),
      do: Phoenix.PubSub.subscribe(App.PubSub, Team.topic(socket.assigns.current_team.id))

    {:ok, socket}
  end

  def handle_params(params, _uri, socket) do
    socket = assign(socket, review: nil, reviewed_at: nil, selected: MapSet.new(), failures: [])
    {:noreply, load(socket, params["id"])}
  end

  defp load(socket, id) do
    activity = socket.assigns.current_team |> Activity.find!(id) |> Repo.preload(:team)

    if Activity.deleted?(activity),
      do: Web.ActivityLive.leave_deleted(socket, activity),
      else:
        socket
        |> assign(page_title: "#{activity.title} · Attendance", activity: activity)
        |> load_times()
        |> load_no_shows()
  end

  def handle_info({:activity_changed, id}, %{assigns: %{activity: %{id: id}}} = socket),
    do: {:noreply, load(socket, id)}

  def handle_info({:activity_changed, _other_activity}, socket), do: {:noreply, socket}
  def handle_info({:item_files_changed, _item, _model}, socket), do: {:noreply, socket}

  # The Dashboard's news, on the same team topic.
  def handle_info({:team_refreshed, _id}, socket), do: {:noreply, socket}
  def handle_info(:to_do_changed, socket), do: {:noreply, socket}

  def handle_info({:synced, lists}, socket) do
    if Activity.synced?(lists),
      do: {:noreply, load(socket, socket.assigns.activity.id)},
      else: {:noreply, socket}
  end

  # Reads D4H live, so the plan matches D4H now.
  def handle_event("review", _params, socket), do: {:noreply, open_review(socket, [])}

  # Followed up, with what they heard if anything (#650).
  def handle_event("follow-up", %{"id" => id} = params, socket) do
    %{current_team: team, current_user: user} = socket.assigns
    FollowUpNoShow.call(team, id, {:note, params["note"]}, user, DateTime.utc_now())
    {:noreply, load_no_shows(socket)}
  end

  def handle_event("undo-follow-up", %{"id" => id}, socket) do
    %{current_team: team, current_user: user} = socket.assigns
    FollowUpNoShow.call(team, id, nil, user, DateTime.utc_now())
    {:noreply, load_no_shows(socket)}
  end

  # For a member who wasn't a no-show: they told someone, or signed up by mistake.
  def handle_event("remove-no-show", %{"id" => id}, socket) do
    FollowUpNoShow.remove(socket.assigns.current_team, id)
    {:noreply, load_no_shows(socket)}
  end

  def handle_event("select", params, socket),
    do: {:noreply, assign(socket, :selected, MapSet.new(params["keys"] || []))}

  def handle_event("cancel-review", _params, socket),
    do: {:noreply, assign(socket, review: nil, reviewed_at: nil, selected: MapSet.new())}

  # Sends only from a review, whose time says which scans the team admin saw.
  def handle_event("send", _params, %{assigns: %{review: nil}} = socket), do: {:noreply, socket}

  def handle_event("send", params, socket) do
    %{current_team: team, activity: activity, reviewed_at: reviewed_at} = socket.assigns
    keys = params["keys"] || []

    reviewed = %{at: reviewed_at, changes: socket.assigns.review.changes}

    case SendAttendanceToD4H.call(
           team,
           activity,
           socket.assigns.current_user,
           keys,
           reviewed,
           DateTime.utc_now()
         ) do
      {:ok, results} ->
        {:noreply, show_results(socket, results)}

      {:error, :not_reviewed} ->
        {:noreply, review_again(socket, keys)}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, error_text(error, team))}
    end
  end

  # The changes the team admin unchecked stay unchecked.
  defp review_again(socket, keys) do
    unchecked = for %{key: key} <- socket.assigns.review.changes, key not in keys, do: key

    socket
    |> put_flash(:error, error_text(:not_reviewed, socket.assigns.current_team))
    |> open_review(unchecked)
  end

  defp open_review(socket, unchecked) do
    %{current_team: team, activity: activity} = socket.assigns
    now = DateTime.utc_now()

    case SendAttendanceToD4H.review(team, activity, now) do
      {:ok, review} ->
        selected =
          for %{selected: true, key: key} <- review.changes,
              key not in unchecked,
              into: MapSet.new(),
              do: key

        socket
        |> assign(review: review, reviewed_at: now, selected: selected, failures: [])
        |> assign_standings()

      {:error, error} ->
        put_flash(socket, :error, error_text(error, team))
    end
  end

  defp show_results(socket, results) do
    failures = for {change, {:error, message}} <- results, do: {change, message}
    saved = length(results) - length(failures)
    kind = if failures == [], do: :info, else: :error

    socket
    |> assign(review: nil, reviewed_at: nil, selected: MapSet.new(), failures: failures)
    |> load_no_shows()
    |> put_flash(kind, sent_text(saved, length(failures)))
  end

  defp send_label(0), do: "Send no changes"

  defp send_label(count),
    do: "Send #{Service.Format.count(count, one: "%d change", many: "%d changes")}"

  defp sent_text(0, 0), do: "No changes sent."
  defp sent_text(saved, 0), do: "#{count_changes(saved)} sent."
  defp sent_text(0, failed), do: "#{count_changes(failed)} did not go through."

  defp sent_text(saved, failed),
    do: "#{count_changes(saved)} sent. #{count_changes(failed)} did not go through."

  defp count_changes(n),
    do: Service.Format.count(n, one: "%d attendance change", many: "%d attendance changes")

  defp error_text(:published, team), do: published_text(team)

  defp error_text(:not_reviewed, _team),
    do: "Times changed since you opened this review. Check them, then send."

  defp error_text(:deleted, _team), do: "This activity is deleted. Nothing can be sent to it."
  defp error_text(:no_team_key, _team), do: "Save your team's access key in team settings first."

  defp error_text(%D4H.Error{status: status} = error, team) when status in [400, 404],
    do:
      "#{D4H.service_name(team)} cannot find this activity. It may have been deleted or changed. #{Exception.message(error)}"

  defp error_text(error, team), do: D4H.error_text(team, error)

  defp published_text(team),
    do:
      "Nothing to send: the activity is published, so its attendance is final. " <>
        D4H.unpublish_text(team)

  # "Followed up by sam@example.com, Oct 26, 19:05"
  defp followed_up_text(no_show, timezone) do
    by = if no_show.followed_up_by_user, do: " by #{no_show.followed_up_by_user.email}"
    "Followed up#{by}, #{Service.Format.month_day_time(no_show.followed_up_at, timezone)}"
  end

  defp load_no_shows(socket) do
    socket
    |> assign(no_shows: NoShow.get_all(socket.assigns.activity))
    |> assign_standings()
  end

  # The standing of everyone in the page's three member tables.
  defp assign_standings(socket) do
    %{times: times, no_shows: no_shows, review: review, current_team: team} = socket.assigns
    changes = if review, do: review.changes, else: []
    members = Enum.map(times ++ no_shows ++ changes, & &1.member)
    assign(socket, :standings, Standing.by_member(team, members, DateTime.utc_now()))
  end

  defp load_times(socket) do
    activity = socket.assigns.activity
    scans = AttendanceScan.get_all(activity)

    assign(socket,
      times: BuildAttendanceTimes.call(activity, scans, activity.team.timezone),
      yet_to_arrive: activity |> Attendance.signed_up_members() |> BuildYetToArrive.call(scans)
    )
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Activities" path={~p"/teams/#{@current_team}/activities"} />
      <:item
        label={"#{@activity.ref_id}"}
        path={~p"/teams/#{@current_team}/activities/#{@activity.id}"}
      />
      <:item label="Attendance" />
    </.breadcrumbs>
    <h1 class="title">{@activity.title}</h1>
    <%!-- Secondary: Review changes is the page's one main action. --%>
    <.button
      id="take-attendance"
      navigate={~p"/teams/#{@current_team}/activities/#{@activity.id}/take-attendance"}
    >
      Take attendance
    </.button>

    <h2 class="heading mt-8">Arrivals and departures</h2>
    <.times_section times={@times} standings={@standings} activity={@activity} />

    <div :if={@yet_to_arrive.signed_up > 0} id="yet-to-arrive-section">
      <h2 class="heading mt-4">Yet to arrive · {count_text(@yet_to_arrive)}</h2>
      <p>
        Members signed up who have not arrived. Call or text to check whether they're still
        coming.
      </p>
      <.yet_to_arrive_list yet_to_arrive={@yet_to_arrive} contacts? class="md:max-w-xl" />
    </div>

    <h2 class="heading mt-4">Send attendance</h2>
    <.failures_section failures={@failures} />
    <.send_section
      review={@review}
      selected={@selected}
      times={@times}
      standings={@standings}
      activity={@activity}
    />

    <div :if={@no_shows != []} id="no-shows">
      <h2 class="heading mt-4">No-shows</h2>
      <.no_shows_section no_shows={@no_shows} standings={@standings} activity={@activity} />
    </div>
    """
  end

  attr :no_shows, :list, required: true
  attr :standings, :map, required: true
  attr :activity, :any, required: true

  defp no_shows_section(assigns) do
    ~H"""
    <p>
      These members signed up and did not arrive. Check that each one is OK, then mark them
      followed up. Remove anyone who was not a no-show: they told someone, or signed up by
      mistake.
    </p>
    <.table
      id="no-show-list"
      rows={@no_shows}
      row_id={&"no-show-#{&1.id}"}
      class="table-striped table-stack md:w-fit"
    >
      <:col :let={no_show} label="Member" class="stack-title">
        <.member_cell
          member={no_show.member}
          team={@activity.team}
          standing={@standings[no_show.member.id]}
        />
      </:col>
      <:col :let={no_show} label="Phone" class="whitespace-nowrap stack-optional">
        <.phone
          id={"no-show-#{no_show.id}"}
          phone={no_show.member.phone}
          call_and_text
          missing="No mobile number"
          class="mt-1"
        />
      </:col>
      <:col :let={no_show} label="Email" class="stack-full stack-optional break-all">
        <.email id={"no-show-#{no_show.id}-email"} email={no_show.member.email} />
      </:col>
      <:col :let={no_show} label="Followed up" class="stack-full">
        <div :if={no_show.followed_up_at} id={"followed-up-#{no_show.id}"}>
          <p :if={no_show.note} class="mb-0">{no_show.note}</p>
          <p class="hint mb-1">
            {followed_up_text(no_show, @activity.team.timezone)}
          </p>
          <.button
            id={"undo-follow-up-#{no_show.id}"}
            size={:sm}
            phx-click="undo-follow-up"
            phx-value-id={no_show.id}
          >
            Undo
          </.button>
        </div>
        <form
          :if={!no_show.followed_up_at}
          id={"follow-up-form-#{no_show.id}"}
          phx-submit="follow-up"
          phx-value-id={no_show.id}
          class="flex flex-wrap items-center gap-2"
        >
          <input
            type="text"
            name="note"
            class="input-sm"
            size="28"
            maxlength="200"
            aria-label={"What you heard from #{no_show.member.name} (optional)"}
            placeholder="What you heard (optional)"
          />
          <.button id={"follow-up-#{no_show.id}"} size={:sm}>Mark followed up</.button>
        </form>
      </:col>
      <:col :let={no_show} label="" class="w-px whitespace-nowrap">
        <.button
          id={"remove-no-show-#{no_show.id}"}
          size={:sm}
          variant={:danger}
          phx-click="remove-no-show"
          phx-value-id={no_show.id}
          data-confirm={"Remove #{no_show.member.name} from No-shows? Do this when they were not a no-show. They stop counting on their Standing tab."}
          data-confirm-button="Remove"
        >
          Remove
        </.button>
      </:col>
    </.table>
    """
  end

  attr :failures, :list, required: true

  defp failures_section(assigns) do
    ~H"""
    <div :if={@failures != []} id="failures" class="mb-4">
      <p class="text-danger-text font-semibold">These changes did not go through:</p>
      <ul>
        <li :for={{change, message} <- @failures}>{change.member.name}: {message}</li>
      </ul>
    </div>
    """
  end

  attr :review, :any, required: true
  attr :selected, :any, required: true
  attr :times, :list, required: true
  attr :standings, :map, required: true
  attr :activity, :any, required: true

  defp send_section(%{review: nil} = assigns) do
    ~H"""
    <div id="send-start">
      <p>
        Review the changes before SAR Duty makes them. Members who arrived are marked attended
        with their times. Members who signed up or did not reply, and did not arrive, are
        marked absent.
      </p>
      <.button
        id="review"
        variant={:primary}
        phx-click="review"
        phx-disable-with="Checking attendance…"
      >
        Review changes
      </.button>
    </div>
    """
  end

  defp send_section(%{review: %{published: true}} = assigns) do
    ~H"""
    <.warning_text id="published">{published_text(@activity.team)}</.warning_text>
    """
  end

  defp send_section(assigns) do
    %{review: review, selected: selected} = assigns

    count =
      Enum.count(review.changes, &(SendAttendanceToD4H.sendable?(&1) and &1.key in selected))

    # With every change unchecked, Send sends none and still clears Needs attention.
    assigns =
      assign(assigns,
        count: count,
        sendable?: Enum.any?(review.changes, &SendAttendanceToD4H.sendable?/1)
      )

    ~H"""
    <.form for={%{}} id="send-form" phx-change="select" phx-submit="send">
      <p :if={@review.changes == []} id="no-changes">
        No changes. Nobody has been scanned.
      </p>
      <.table
        :if={@review.changes != []}
        id="changes"
        rows={@review.changes}
        row_id={&"change-#{&1.key}"}
        class="table-striped table-stack"
      >
        <:col :let={change} label="" class="w-px stack-check" select_all>
          <input
            :if={SendAttendanceToD4H.sendable?(change)}
            type="checkbox"
            id={"select-#{change.key}"}
            name="keys[]"
            value={change.key}
            checked={change.key in @selected}
          />
        </:col>
        <:col :let={change} label="Member" class="stack-title">
          <.member_cell
            member={change.member}
            team={@activity.team}
            standing={@standings[change.member.id]}
            label_for={"select-#{change.key}"}
          />
        </:col>
        <:col :let={change} label="Change">
          <span class={action_class(change.action)}>{action_text(change.action)}</span>
        </:col>
        <:col :let={change} label="Times" class="whitespace-nowrap stack-optional">
          <span :if={change.arrived_at}>
            {time_text(change.arrived_at, @activity)}–{time_text(change.left_at, @activity)}
          </span>
        </:col>
        <:col :let={change} label="Status now">{status_text(change.status)}</:col>
        <:col :let={change} label="Notes" class="stack-full stack-optional">
          <span :for={note <- change.notes} class={["block", note_class(note)]}>
            {note_text(note)}
          </span>
        </:col>
      </.table>
      <.form_actions class="mt-2">
        <.button id="send" variant={:success} disabled={not @sendable?} phx-disable-with="Sending…">
          {send_label(@count)}
        </.button>
        <.button type="button" phx-click="cancel-review">Cancel</.button>
      </.form_actions>
    </.form>
    """
  end

  defp action_text(:update), do: "Attended"
  defp action_text(:create), do: "Attended, not signed up"
  defp action_text(:absent), do: "Absent"
  defp action_text(:unchanged), do: "No change"
  defp action_text(:blocked), do: "Fix the times first"

  defp action_class(:absent), do: "text-danger-text font-semibold"
  defp action_class(:blocked), do: "text-danger-text"
  defp action_class(:unchanged), do: "text-text-muted"
  defp action_class(_action), do: "text-success-text font-semibold"

  defp status_text(nil), do: "Not listed"
  defp status_text("requested"), do: "No reply"
  defp status_text("attending"), do: "Signed up"
  defp status_text("absent"), do: "Absent"
  defp status_text(status), do: status

  attr :times, :list, required: true
  attr :standings, :map, required: true
  attr :activity, :any, required: true

  defp times_section(%{times: []} = assigns) do
    ~H"""
    <p id="no-times">
      Nobody has arrived yet. Members show here as Take attendance records them.
    </p>
    """
  end

  defp times_section(assigns) do
    ~H"""
    <p>
      {Service.Format.count(length(@times), one: "%d member", many: "%d members")}. SAR Duty uses
      the start time for anyone who arrives within {Service.Format.duration(
        BuildAttendanceTimes.grace_minutes()
      )} of the start, early or late. It uses the end time for anyone who leaves within {Service.Format.duration(
        BuildAttendanceTimes.grace_minutes()
      )} of the end.
    </p>
    <.table id="times" rows={@times} class="table-striped table-stack md:w-fit">
      <:col :let={row} label="Member" class="stack-title">
        <.member_cell member={row.member} team={@activity.team} standing={@standings[row.member.id]} />
      </:col>
      <:col :let={row} label="Arrived" align="right">
        {time_text(row.arrived_at, @activity)}
      </:col>
      <:col :let={row} label="Left" align="right">
        {time_text(row.left_at, @activity)}
      </:col>
      <:col :let={row} label="Notes" class="stack-full stack-optional">
        <span :for={note <- row.notes} class={["block", note_class(note)]}>{note_text(note)}</span>
      </:col>
      <:col :let={row} label="Recorded by" class="stack-full stack-optional">
        {Enum.join(row.recorded_by, ", ")}
      </:col>
    </.table>
    """
  end

  defp time_text(at, %{team: %{timezone: timezone}} = activity) do
    if BuildAttendanceTimes.outside_days?(activity, at, timezone),
      do: Service.Format.month_day_time(at, timezone),
      else: Service.Format.time_short(at, timezone)
  end

  defp note_class(:left_before_arriving), do: "text-danger-text"

  defp note_class(note)
       when note in [:signed_up_without_scan, :no_reply_without_scan, :outside_days],
       do: "font-semibold"

  defp note_class(_note), do: "text-text-muted"

  defp note_text(:no_arrival), do: "No arrival scan. Uses the start time."
  defp note_text(:no_departure), do: "No departure scan. Uses the end time."

  defp note_text(:left_before_arriving),
    do: "Left before arriving. Fix the times in Take attendance."

  defp note_text(:outside_days),
    do: "Not on a day of the activity. Make sure the time is right."

  defp note_text(:signed_up_without_scan), do: "Signed up, but no scan. Uncheck if they came."
  defp note_text(:no_reply_without_scan), do: "No reply, no scan. Uncheck if they came."
end
