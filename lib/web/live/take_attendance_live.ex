defmodule Web.TakeAttendanceLive do
  use Web, {:live_view_app_layout, access: :team}

  import Web.Components.CopyButton
  import Web.Components.OpenOnDevice

  alias App.Model.Activity
  alias App.Model.AttendanceScan
  alias Service.Format
  alias Web.Components.Reply

  # The team's Take attendance page (#475): the activities taking attendance now, and
  # what's coming up, and for a team admin the finished ones whose attendance is still to
  # send. Every row opens its scanner, which says when a member can start. It
  # never opens a scanner by itself, so the page always says what it is. It looks again
  # each minute, so an activity moves to Now when its window opens. Its address doesn't
  # change, so a team prints a QR code of it; logged out, it goes to the login page, and
  # logging in comes back here. It sits in the app layout, as the side navigation's other
  # pages do; the scanner it opens is the narrow page. Beside the lists, Open on the iPad
  # has the QR code, for a computer only: a touch screen is the device already.
  @tick_ms :timer.minutes(1)

  def mount(_params, _session, socket) do
    if connected?(socket), do: Process.send_after(self(), :tick, @tick_ms)
    url = Web.Endpoint.url() <> ~p"/teams/#{socket.assigns.current_team}/take-attendance"

    {:ok,
     socket
     |> assign(page_title: "Take attendance", url: url)
     |> load(DateTime.utc_now())}
  end

  def handle_info(:tick, socket) do
    Process.send_after(self(), :tick, @tick_ms)
    {:noreply, load(socket, DateTime.utc_now())}
  end

  defp load(socket, now) do
    %{current_team: team, team_admin?: team_admin?} = socket.assigns

    assign(socket,
      now: now,
      activities: Activity.taking_attendance_now(team, now),
      finished: if(team_admin?, do: finished(team, now), else: []),
      coming_up: Activity.taking_attendance_later(team, now)
    )
  end

  defp finished(team, now) do
    for activity <- Activity.taking_attendance_late(team, now),
        do: {activity, AttendanceScan.not_sent_counts(activity, now)}
  end

  @doc """
  Whether a page logging in returns to is a Take attendance page, the team's or an
  activity's, so the login pages say what logging in is for.
  """
  def path?(path) when is_binary(path),
    do: String.match?(path, ~r{^/teams/[^/]+/(activities/[^/]+/)?take-attendance$})

  def path?(_path), do: false

  defp scanner_path(team, activity),
    do: ~p"/teams/#{team}/activities/#{activity.id}/take-attendance"

  def render(assigns) do
    ~H"""
    <h1 class="title">Take attendance</h1>
    <p id="intro" class="lead">
      Scan ID cards as members arrive and leave.
    </p>

    <div class="md:flex md:gap-8">
      <div class="md:w-2/3 min-w-0">
        <.lists
          activities={@activities}
          finished={@finished}
          coming_up={@coming_up}
          team={@current_team}
          team_admin?={@team_admin?}
          now={@now}
        />
      </div>
      <.open_on_device id="open-on-ipad" heading="Open on the iPad" url={@url}>
        <p>Scan the code with the iPad's camera, or open this address on it:</p>
        <p class="hint">
          <.copy_button
            id="ipad-address"
            value={@url}
            label="Copy link"
            text={String.replace(@url, ~r{^https?://}, "")}
          />
        </p>
        <p class="hint mb-0">
          Print the code for the hall. It opens this page, and the address never changes.
        </p>
      </.open_on_device>
    </div>
    """
  end

  attr :activities, :list, required: true
  attr :finished, :list, required: true
  attr :coming_up, :list, required: true
  attr :team, :any, required: true
  attr :team_admin?, :boolean, required: true
  attr :now, :any, required: true

  defp lists(assigns) do
    ~H"""
    <section id="now" class="mt-8">
      <h2 class="heading">Now</h2>
      <ul :if={@activities != []} id="activities" class="row-links">
        <.activity_row
          :for={activity <- @activities}
          id={"activity-#{activity.id}"}
          activity={activity}
          navigate={scanner_path(@team, activity)}
          team={@team}
          now={@now}
        />
      </ul>
      <p :if={@activities == []} id="no-activity">No activity now.</p>
    </section>

    <section :if={@finished != []} id="finished" class="mt-8">
      <h2 class="heading">Finished</h2>
      <p class="hint">
        The last {Format.days(Activity.attendance_finished_days())}, until you send the attendance or publish the activity.
      </p>
      <ul class="row-links">
        <.activity_row
          :for={{activity, not_sent} <- @finished}
          id={"finished-#{activity.id}"}
          activity={activity}
          not_sent={not_sent}
          navigate={scanner_path(@team, activity)}
          team={@team}
          now={@now}
        />
      </ul>
    </section>

    <section id="coming-up" class="mt-8">
      <h2 class="heading">Coming up</h2>
      <%= if @coming_up != [] do %>
        <p id="opens-at" class="hint">
          <%= if @team_admin? do %>
            Members can take attendance from {window_hours()} before each starts. You can at any time.
          <% else %>
            Taking attendance opens {window_hours()} before each starts.
          <% end %>
        </p>
        <ul class="row-links">
          <.activity_row
            :for={activity <- @coming_up}
            id={"coming-#{activity.id}"}
            activity={activity}
            navigate={scanner_path(@team, activity)}
            team={@team}
            now={@now}
          />
        </ul>
      <% else %>
        <p id="nothing-coming">Nothing coming up.</p>
      <% end %>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :activity, :any, required: true
  attr :navigate, :string, required: true
  attr :not_sent, :map, default: nil, doc: "`AttendanceScan.not_sent_counts/2`'s"
  attr :team, :any, required: true
  attr :now, :any, required: true

  defp activity_row(assigns) do
    ~H"""
    <li>
      <.row_link id={@id} navigate={@navigate}>
        <strong class="text-link text-lg">{@activity.title}</strong>
        <span class="hint block">
          <.activity_kind_mark activity={@activity} />
          · {when_text(@activity, @team, @now)}<span :if={@activity.address}> · {@activity.address}</span>
        </span>
        <span :if={@not_sent} class="hint block">{Reply.not_sent_text(@not_sent)}</span>
      </.row_link>
    </li>
    """
  end

  defp window_hours, do: Format.duration(Activity.attendance_window_hours() * 60)

  defp when_text(activity, team, now) do
    "#{Format.day_coming_up(activity.started_at, now, team.timezone)} " <>
      "#{Format.time_short(activity.started_at, team.timezone)}–" <>
      Format.time_short(activity.finished_at, team.timezone)
  end
end
