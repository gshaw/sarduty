defmodule Web.ActivityTakeAttendanceLive do
  # Members take attendance too (#475): a scan, a pick, and an undo are theirs. The
  # camera hook in qr_scanner.js sends `scanned` and `scan_failed`.
  use Web,
      {:live_view_narrow_layout,
       size: :tool,
       access: :team,
       view_events: ~w(set_kind change show_time clear_override scan_failed),
       member_events: ~w(scanned pick undo)}

  import Web.Components.Scanner
  import Web.Components.YetToArrive

  alias App.Model.Activity
  alias App.Model.Attendance
  alias App.Model.AttendanceScan
  alias App.Model.Member
  alias App.Model.MemberCard
  alias App.Model.Standing
  alias App.Operation.BuildYetToArrive
  alias App.Operation.RecordAttendanceScan
  alias App.Repo
  alias Service.Like

  # Taking attendance for one activity (#475): team admins at any time, and members from 2
  # hours before it starts until 2 hours after it ends (Activity.take_attendance?/3). It
  # records ID card scans and members picked by name, and lists what it has recorded so a
  # mistake can be undone. Every scan and Undo checks again, and so does a tick each
  # minute, so a page left open opens and stops with the window. Nothing reaches D4H
  # until a team admin sends it from the Attendance page. Under the name box, Arriving
  # lists Yet to arrive and Leaving lists Here now, each name a tap from recorded (#998).
  @max_name_matches 8
  @recent_count 30
  # A good scan's confirmation shows this long, then the page is ready for the next. Every
  # read leaves the camera's picture after it, so the aim square comes back (#752).
  @confirm_ms 3000
  @tick_ms :timer.minutes(1)

  def mount(%{"id" => id}, _session, socket) do
    activity = socket.assigns.current_team |> Activity.find!(id) |> Repo.preload(:team)

    if Activity.deleted?(activity),
      do: {:ok, Web.ActivityLive.leave_deleted(socket, activity)},
      else: {:ok, open(socket, activity)}
  end

  defp open(socket, activity) do
    now = DateTime.utc_now()

    if connected?(socket) do
      Phoenix.PubSub.subscribe(App.PubSub, AttendanceScan.topic(activity.id))
      Process.send_after(self(), :tick, @tick_ms)
    end

    retiring = Standing.retiring_ids(activity.team)

    members =
      activity.team_id
      |> Member.get_all()
      |> Enum.filter(&(Member.current?(&1, now) and Member.counted?(&1, retiring)))

    socket
    |> assign(
      page_title: "#{activity.title} · Take attendance",
      activity: activity,
      recorder: recorder(socket.assigns, now),
      others_now?: others_now?(activity, now),
      team: activity.team,
      members: members,
      kind: "arrived",
      override: "",
      show_time: false,
      search: "",
      matches: [],
      message: nil,
      picture: nil,
      tapped: nil,
      scan_failed: false
    )
    |> assign_closed(now)
    |> load_scans()
  end

  # Why the door can't take attendance now, or nil when it can.
  defp assign_closed(socket, now) do
    socket =
      assign(socket,
        needs_time?: RecordAttendanceScan.needs_time?(socket.assigns.activity, now)
      )

    case socket |> door() |> RecordAttendanceScan.check_open(now) do
      :ok -> assign(socket, closed: nil)
      {:error, reason} -> assign(socket, closed: reason)
    end
  end

  # The member who takes attendance, so Recorded by names them: the user's member login,
  # or a team admin's member on a team with member logins off, found as replies find them.
  defp recorder(%{current_member: %Member{} = member}, _now), do: member

  defp recorder(%{current_team: team, current_user: user}, now),
    do: Member.find_by_email(team, user.email, now)

  # Who takes attendance, for RecordAttendanceScan.
  defp door(socket) do
    %{
      activity: socket.assigns.activity,
      user: socket.assigns.current_user,
      member: socket.assigns.recorder,
      team_admin?: socket.assigns.team_admin?
    }
  end

  def handle_info(:attendance_scans_changed, socket), do: {:noreply, load_scans(socket)}

  def handle_info(:tick, socket) do
    Process.send_after(self(), :tick, @tick_ms)
    now = DateTime.utc_now()
    socket = reload(socket, now)
    {:noreply, assign(socket, others_now?: others_now?(socket.assigns.activity, now))}
  end

  # Only clears the confirmation it was set for, not a newer one. A problem stays in the
  # band until the next read, but leaves the picture.
  def handle_info({:clear_tapped, tapped}, socket) do
    if socket.assigns.tapped == tapped,
      do: {:noreply, assign(socket, tapped: nil)},
      else: {:noreply, socket}
  end

  def handle_info({:clear_message, message}, socket) do
    %{message: shown, picture: picture} = socket.assigns
    good? = message.kind in [:arrived, :left]

    {:noreply,
     socket
     |> assign(picture: if(picture == message, do: nil, else: picture))
     |> assign(message: if(shown == message and good?, do: nil, else: shown))}
  end

  def handle_event("set_kind", %{"kind" => kind}, socket) when kind in ["arrived", "left"],
    do: {:noreply, socket |> assign(kind: kind, message: nil, tapped: nil) |> assign_matches()}

  def handle_event("change", params, socket) do
    socket =
      socket
      |> assign(override: params["override"] || "", search: params["search"] || "")
      |> assign_matches()
      |> clear_time_needed()

    {:noreply, socket}
  end

  def handle_event("show_time", _params, socket), do: {:noreply, assign(socket, show_time: true)}

  def handle_event("clear_override", _params, socket),
    do: {:noreply, assign(socket, override: "", show_time: false)}

  # The scanner sends the time box's value with each read, so the scan uses what the
  # box shows even when the phone never sent a change for it.
  def handle_event("scanned", %{"code" => input} = params, socket) do
    kind = socket.assigns.kind
    override = params["override"] || socket.assigns.override
    hosts = Web.VerifyHost.trusted_hosts()

    socket =
      record(socket, fn door, now ->
        RecordAttendanceScan.from_card(door, input, hosts, kind, override, now)
      end)

    {:noreply, socket}
  end

  # A name tapped in the list under the name box (#998) says so in its row, with Undo,
  # instead of in the band above the camera, so the names under a finger stay put. Like a
  # pick, it submits the whole form, so it carries the time box as it shows.
  def handle_event("pick", %{"tap" => member_id} = params, socket) do
    kind = socket.assigns.kind
    override = params["override"] || ""
    row = listed_row(socket.assigns, member_id)

    socket =
      socket
      |> assign(override: override)
      |> record(&RecordAttendanceScan.from_name(&1, member_id, kind, override, &2), row)

    {:noreply, socket}
  end

  # A member's button submits the whole form, so the pick carries the time box as it
  # shows (#168). Enter in the search box submits with no member: a card's link or code
  # records that card, as a plug-in barcode scanner types it (#484); anything else only
  # searches.
  def handle_event("pick", %{"pick" => member_id} = params, socket) do
    kind = socket.assigns.kind
    override = params["override"] || ""

    socket =
      socket
      |> assign(override: override)
      |> record(&RecordAttendanceScan.from_name(&1, member_id, kind, override, &2))
      |> assign(search: "", matches: [])

    {:noreply, socket}
  end

  def handle_event("pick", params, socket) do
    input = String.trim(params["search"] || "")

    if card_entry?(input) do
      kind = socket.assigns.kind
      override = params["override"] || ""
      hosts = Web.VerifyHost.trusted_hosts()

      socket =
        socket
        |> assign(override: override, search: "", matches: [])
        |> record(&RecordAttendanceScan.from_card(&1, input, hosts, kind, override, &2))
        |> push_event("clear-search", %{})

      {:noreply, socket}
    else
      handle_event("change", params, socket)
    end
  end

  # Undo on a row just tapped puts the name back in the list, which says enough.
  def handle_event("undo", %{"id" => scan_id}, socket) do
    tapped? = "#{socket.assigns.tapped[:scan_id]}" == scan_id

    socket =
      with_open_door(socket, fn socket, now ->
        case socket |> door() |> RecordAttendanceScan.undo(scan_id, now) do
          :ok when tapped? -> assign(socket, tapped: nil)
          :ok -> assign(socket, message: %{kind: :info, text: "Scan removed."})
          # Closed between the check and the undo.
          {:error, _reason} -> assign_closed(socket, now)
        end
      end)

    {:noreply, socket}
  end

  def handle_event("scan_failed", _params, socket),
    do: {:noreply, assign(socket, :scan_failed, true)}

  defp clear_time_needed(%{assigns: %{message: %{reason: :time_needed}, override: time}} = socket)
       when time != "",
       do: assign(socket, message: nil, picture: nil)

  defp clear_time_needed(socket), do: socket

  # `row` is what the list under the name box showed for a tapped name, or nil.
  defp record(socket, record, row \\ nil) do
    with_open_door(socket, fn socket, now ->
      result = socket |> door() |> record.(now)
      message = message(result, socket.assigns.team)
      socket = push_event(socket, "scan-sound", %{sound: message.kind})

      case {result, row} do
        {{:ok, scan}, %{}} -> show_tapped(socket, scan, message, row)
        _other -> show_message(socket, message)
      end
    end)
  end

  defp show_message(socket, message) do
    Process.send_after(self(), {:clear_message, message}, @confirm_ms)
    assign(socket, message: message, picture: message)
  end

  defp show_tapped(socket, scan, message, row) do
    tapped = %{
      member_id: scan.member_id,
      scan_id: scan.id,
      text: message.text,
      icon: message_icon(message.kind),
      row: row
    }

    Process.send_after(self(), {:clear_tapped, tapped}, @confirm_ms)
    assign(socket, tapped: tapped)
  end

  # What the list under the name box shows for a member, so their row stays while it
  # says they were recorded.
  defp listed_row(%{kind: "arrived", yet_to_arrive: listed}, member_id),
    do: Enum.find(listed.yet_to_arrive, &("#{&1.id}" == member_id))

  defp listed_row(%{kind: "left", yet_to_arrive: listed}, member_id),
    do: Enum.find(listed.here, &("#{&1.member_id}" == member_id))

  # The members in the list under the name box, whom a search finds first.
  defp listed_ids(%{kind: "arrived", yet_to_arrive: listed}),
    do: MapSet.new(listed.yet_to_arrive, & &1.id)

  defp listed_ids(%{kind: "left", yet_to_arrive: listed}),
    do: MapSet.new(listed.here, & &1.member_id)

  # Each name found, with where they stand tonight: signed up, arrived, or left.
  defp assign_matches(socket) do
    %{search: search, members: members} = socket.assigns

    found =
      if card_text?(search), do: [], else: matches(members, search, listed_ids(socket.assigns))

    assign(socket, matches: Enum.map(found, &%{member: &1, hint: match_hint(&1, socket.assigns)}))
  end

  defp match_hint(member, %{last_scans: last_scans, yet_to_arrive: listed, team: team}) do
    case last_scans[member.id] do
      nil ->
        if Enum.any?(listed.yet_to_arrive, &(&1.id == member.id)), do: "Signed up"

      scan ->
        time = scan |> AttendanceScan.time() |> Service.Format.time_short(team.timezone)
        if scan.kind == "arrived", do: "Arrived #{time}", else: "Left #{time}"
    end
  end

  # Runs `action` with the socket read again, while the door may take attendance. A team
  # admin viewing as a member never gets here: Web.UserAuth refuses their scans (#440).
  defp with_open_door(socket, action) do
    now = DateTime.utc_now()
    socket = reload(socket, now)

    cond do
      Activity.deleted?(socket.assigns.activity) -> socket
      socket.assigns.closed -> assign(socket, message: nil)
      true -> action.(socket, now)
    end
  end

  # Reads the activity again, so a new time or title shows, and one deleted since the page
  # opened leaves it.
  defp reload(socket, now) do
    activity = socket.assigns.activity |> Repo.reload!() |> Repo.preload(:team)
    socket = assign(socket, activity: activity, team: activity.team)

    if Activity.deleted?(activity),
      do: Web.ActivityLive.leave_deleted(socket, activity),
      else: assign_closed(socket, now)
  end

  # Another activity is taking attendance, so whoever holds the iPad can switch to it:
  # one that overlaps, or tonight's when this page is still on last week's.
  defp others_now?(activity, now) do
    activity.team
    |> Activity.taking_attendance_now(now)
    |> Enum.any?(&(&1.id != activity.id))
  end

  # `kind` is `:arrived` or `:left` for a good scan, `:error`, or `:info`, and picks the
  # colour and the scan's sound. `text` is the band's sentence. On the camera's picture,
  # `title` is big, a good scan's member, and `detail` under it.
  defp message({:ok, scan}, team) do
    name = scan.member.name
    time = scan |> AttendanceScan.time() |> Service.Format.time_short(team.timezone)

    case scan.kind do
      "arrived" ->
        %{
          kind: :arrived,
          text: "#{name} arrived at #{time}.",
          title: name,
          detail: "Arrived #{time}"
        }

      "left" ->
        %{kind: :left, text: "#{name} left at #{time}.", title: name, detail: "Left #{time}"}
    end
  end

  defp message({:error, reason}, _team) do
    {title, detail} = error_text(reason)
    text = [title, detail] |> Enum.reject(&is_nil/1) |> Enum.join(" ")
    %{kind: :error, reason: reason, text: text, title: title, detail: detail}
  end

  defp error_text(:not_found),
    do: {"No ID card has this code.", "Find the member by name instead."}

  defp error_text(:other_site),
    do: {"This is not a SAR Duty ID card.", "Find the member by name."}

  defp error_text(:other_team), do: {"This ID card is for another team.", nil}

  defp error_text(:revoked),
    do: {"This ID card is cancelled.", "Find the member by name instead."}

  defp error_text(:inactive), do: {"This member is not active.", nil}
  defp error_text(:time_needed), do: {"Set the time first.", "This activity has finished."}
  defp error_text(:bad_time), do: {"Enter the time as hours and minutes, like 09:30.", nil}

  # Signed up is read again with the scans, so the 10-minute sync's changes show too.
  defp load_scans(socket) do
    activity = socket.assigns.activity
    all_scans = AttendanceScan.get_all(activity)
    yet_to_arrive = activity |> Attendance.signed_up_members() |> BuildYetToArrive.call(all_scans)
    scans = all_scans |> Enum.reverse() |> Enum.take(@recent_count)
    %{team: team, team_admin?: team_admin?} = socket.assigns
    members = Enum.map(scans, & &1.member)
    standings = Standing.visible_by_member(team, members, DateTime.utc_now(), team_admin?)

    socket
    |> assign(scans: scans, yet_to_arrive: yet_to_arrive, standings: standings)
    |> assign(last_scans: Map.new(all_scans, &{&1.member_id, &1}))
    |> assign_matches()
  end

  @doc """
  Current members whose name contains every word typed, up to #{@max_name_matches}: those
  in `first`, the ids listed under the name box, before the rest of the team.
  """
  def matches(_members, search, _first) when byte_size(search) < 2, do: []

  def matches(members, search, first) do
    words = search |> Like.fold() |> String.split()

    members
    |> Enum.filter(fn member ->
      name = Like.fold(member.name)
      Enum.all?(words, &String.contains?(name, &1))
    end)
    |> Enum.sort_by(&{&1.id not in first, &1.name})
    |> Enum.take(@max_name_matches)
  end

  # Two letters start a search, which takes the list's place under the name box.
  defp searching?(search), do: search |> String.trim() |> String.length() >= 2

  @doc """
  Whether text in the name box is a card's link or code rather than a name. A printed
  code has a dash and almost every code has a digit; names have neither.
  """
  def card_entry?(text) do
    String.contains?(text, "://") or
      (MemberCard.normalize_code(text) != nil and String.match?(text, ~r/[\d-]/))
  end

  # As card_entry?/1, but also true while a scanner is still typing a link, so the name
  # search doesn't say "no member" at each character.
  defp card_text?(text) do
    text = text |> String.trim() |> String.downcase()
    String.starts_with?(text, "ht") or card_entry?(text)
  end

  attr :message, :any, required: true

  # Big and coloured, so the person at the door sees each scan land at a glance. While the
  # camera runs, a read shows on its picture instead.
  defp message(%{message: %{kind: :info}} = assigns) do
    ~H"""
    <p id="message" role="status" class="mt-4 mb-0 font-semibold">{@message.text}</p>
    """
  end

  defp message(assigns) do
    ~H"""
    <.band
      id="message"
      role="status"
      kind={message_kind(@message.kind)}
      icon={message_icon(@message.kind)}
      title={@message.text}
      class="door-band mt-4"
    />
    """
  end

  defp message_kind(:arrived), do: :success
  defp message_kind(:left), do: :info
  defp message_kind(:error), do: :danger

  defp message_icon(:arrived), do: "log-in"
  defp message_icon(:left), do: "log-out"
  defp message_icon(:error), do: "circle-alert"

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Activities" path={~p"/teams/#{@team}/activities"} />
      <:item label={"#{@activity.ref_id}"} path={~p"/teams/#{@team}/activities/#{@activity.id}"} />
      <:item label="Take attendance" />
    </.breadcrumbs>
    <h1 class="title mb-1">{@activity.title}</h1>
    <p id="activity-summary" class="text-text-muted">
      {when_text(@activity, @team)}<span :if={@activity.address}> · {@activity.address}</span>
    </p>
    <p :if={@others_now?} class="action">
      <.a id="other-activities" navigate={~p"/teams/#{@team}/take-attendance"}>Other activities now</.a>
    </p>

    <p :if={@closed} id="closed" class="mt-4 font-semibold">
      {closed_text(@closed, @activity, @team)}
    </p>
    <div :if={!@closed} id="controls" class="door-controls">
      <div id="kind" class="mt-4 flex gap-2" role="group" aria-label="Members are">
        <.button
          :for={{kind, label} <- [{"arrived", "Arriving"}, {"left", "Leaving"}]}
          id={"kind-#{kind}"}
          type="button"
          variant={if @kind == kind, do: :primary, else: :default}
          class="flex-1"
          aria-pressed={to_string(@kind == kind)}
          phx-click="set_kind"
          phx-value-kind={kind}
          data-return-focus
        >
          {label}
        </.button>
      </div>

      <.message :if={@message} message={@message} />

      <div id="door" class={["door", @needs_time? && "asks-time"]}>
        <form id="door-form" phx-change="change" phx-submit="pick" class="contents">
          <.time_box :if={@needs_time?} needed?={true} open?={true} override={@override} />

          <div class="door-scan">
            <.qr_scanner
              label="Scan ID cards"
              variant={:success}
              hint="Hold the ID card in the square"
              data-continuous
              data-override-input="override"
            >
              <:result :if={@picture} kind={message_kind(@picture.kind)}>
                <.icon name={message_icon(@picture.kind)} />
                <p class="scanner-result-title">{@picture.title}</p>
                <p :if={@picture.detail} class="scanner-result-detail">{@picture.detail}</p>
              </:result>
            </.qr_scanner>
            <p :if={@scan_failed} id="scan-failed" class="text-danger-text">
              The camera did not start. Allow camera access, or find members by name.
            </p>
          </div>

          <div class="door-names">
            <.input
              type="search"
              id="search"
              name="search"
              value={@search}
              label="Find a member by name"
              autocomplete="off"
              phx-debounce="150"
              phx-hook="ScannerInput"
            >
              Or scan an ID card with a plug-in barcode scanner.
            </.input>
            <ul :if={@matches != []} id="matches" class="-mt-4 mb-4">
              <.name_row
                :for={match <- @matches}
                id={"match-#{match.member.id}"}
                name={match.member.name}
              >
                <:detail :if={match.hint}>{match.hint}</:detail>
                <.button
                  id={"pick-#{match.member.id}"}
                  type="submit"
                  name="pick"
                  value={match.member.id}
                >
                  {record_text(@kind)}
                </.button>
              </.name_row>
            </ul>
            <p
              :if={@matches == [] and String.length(@search) >= 2 and not card_text?(@search)}
              id="no-matches"
              class="-mt-4"
            >
              No current member has that name.
            </p>
            <div
              :if={@kind == "arrived" and @yet_to_arrive.signed_up > 0 and not searching?(@search)}
              id="arriving-list"
              class="-mt-2 mb-4"
            >
              <h2 class="subheading mb-0">Yet to arrive · {count_text(@yet_to_arrive)}</h2>
              <.yet_to_arrive_list
                yet_to_arrive={@yet_to_arrive}
                contacts?={@team_admin?}
                tapped={@tapped}
              >
                <:action :let={member}>
                  <.button id={"tap-#{member.id}"} type="submit" name="tap" value={member.id}>
                    Record arrival
                  </.button>
                </:action>
              </.yet_to_arrive_list>
            </div>
            <div
              :if={@kind == "left" and not searching?(@search)}
              id="leaving-list"
              class="-mt-2 mb-4"
            >
              <h2 class="subheading mb-0">Here now · {length(@yet_to_arrive.here)}</h2>
              <.here_list here={@yet_to_arrive.here} timezone={@team.timezone} tapped={@tapped}>
                <:action :let={member}>
                  <.button id={"tap-#{member.id}"} type="submit" name="tap" value={member.id}>
                    Record departure
                  </.button>
                </:action>
              </.here_list>
            </div>
          </div>

          <.time_box
            :if={!@needs_time?}
            needed?={false}
            open?={@show_time or @override != ""}
            override={@override}
          />
        </form>

        <section class="door-recorded">
          <h2 class="heading">Recorded</h2>
          <p :if={@scans == []} id="no-scans">Nobody yet. Scans show here as you take them.</p>
          <.table :if={@scans != []} id="scans" rows={@scans} class="table-striped">
            <%!-- No link: the door's tool stays open for the next scan. --%>
            <:col :let={scan} label="Member">
              <.member_cell
                member={scan.member}
                team={@team}
                standing={@standings[scan.member.id]}
                link={false}
              />
            </:col>
            <:col :let={scan} label="Scan" class="whitespace-nowrap">
              {if scan.kind == "arrived", do: "Arrived", else: "Left"} {Service.Format.time_short(
                AttendanceScan.time(scan),
                @team.timezone
              )}
            </:col>
            <:col :let={scan} label="" class="w-px">
              <.button
                id={"undo-#{scan.id}"}
                type="button"
                size={:sm}
                variant={:link}
                phx-click="undo"
                phx-value-id={scan.id}
              >
                Undo
              </.button>
            </:col>
          </.table>
        </section>
      </div>
    </div>

    <p :if={@team_admin?} class="action mt-8">
      <.a
        id="send-attendance"
        navigate={~p"/teams/#{@team}/activities/#{@activity.id}/attendance"}
      >Send attendance</.a>
    </p>
    """
  end

  attr :needed?, :boolean, required: true, doc: "the activity has finished, so it comes first"
  attr :open?, :boolean, required: true
  attr :override, :string, required: true

  defp time_box(assigns) do
    ~H"""
    <div class="door-time">
      <p :if={!@open?} id="set-time-line" class="mb-0">
        Catching up from a paper list?
        <.a id="set-time" href="#" phx-click="show_time">Set the time</.a>
      </p>
      <div :if={@open?}>
        <.input
          type="time"
          id="override"
          name="override"
          value={@override}
          label={if @needed?, do: "Time", else: "Time (optional)"}
        >
          <%= if @needed? do %>
            This activity has finished. Set the time members arrived or left, then record them.
          <% else %>
            Leave this empty to use the time of each scan. Set it to catch up from a paper list.
          <% end %>
        </.input>
        <p :if={@override != ""} id="override-note" class="-mt-4 font-semibold">
          Recording as {@override} ·
          <.a id="clear-override" href="#" phx-click="clear_override">Clear time</.a>
        </p>
      </div>
    </div>
    """
  end

  defp record_text("arrived"), do: "Record arrival"
  defp record_text("left"), do: "Record departure"

  defp when_text(activity, team) do
    "#{Service.Format.day_coming_up(activity.started_at, DateTime.utc_now(), team.timezone)} " <>
      "#{Service.Format.time_short(activity.started_at, team.timezone)}–" <>
      Service.Format.time_short(activity.finished_at, team.timezone)
  end

  # Only a member's window closes; a team admin takes attendance at any time.
  defp closed_text(:not_yet, activity, team) do
    {opens_at, _closes_at} = Activity.attendance_window(activity)

    "You can take attendance from #{window_time(opens_at, team)}, " <>
      "#{window_hours()} before it starts."
  end

  defp closed_text(:closed, activity, team) do
    {_opens_at, closes_at} = Activity.attendance_window(activity)

    "Taking attendance closed at #{window_time(closes_at, team)}. " <>
      "Ask a team admin to add anyone missing."
  end

  defp window_hours, do: Service.Format.duration(Activity.attendance_window_hours() * 60)

  # The time alone today, and with its day otherwise.
  defp window_time(at, team) do
    now = DateTime.utc_now()

    if Service.Format.day_coming_up(at, now, team.timezone) == "Today",
      do: Service.Format.time_short(at, team.timezone),
      else: Service.Format.month_day_time(at, team.timezone)
  end
end
