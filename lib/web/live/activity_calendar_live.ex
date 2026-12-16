defmodule Web.ActivityCalendarLive do
  @moduledoc """
  A month of the team's activities as a paper calendar (#1237), for team admins and
  members. It and Activities' table are two views of one page, with the same title and
  buttons. Both layouts are in the page and CSS shows one: the grid from 640px, and a
  month of dots over a list of days on a phone.
  """
  use Web, {:live_view_app_layout, access: :team}

  import Web.Components.StatSwitch

  alias App.Model.Activity
  alias App.Model.Team
  alias App.ViewData.ActivityCalendar
  alias Service.Format
  alias Service.Period

  @most_dots 4

  # Activities' tiles, without Chores: a chore activity isn't on the calendar. `activity`
  # is the table's own name for this filter in the URL.
  @kinds [
    {nil, "All", "activities"},
    {"incident", "Incidents", "incidents"},
    {"exercise", "Exercises", "exercises"},
    {"event", "Events", "events"}
  ]
  @kind_values for {kind, _label, _noun} <- @kinds, do: kind

  def mount(_params, _session, socket) do
    if connected?(socket),
      do: Phoenix.PubSub.subscribe(App.PubSub, Team.topic(socket.assigns.current_team.id))

    {:ok, assign(socket, reload_pending?: false)}
  end

  def handle_params(params, _uri, socket) do
    month = month!(params["month"], socket.assigns.current_team)
    {:noreply, load(socket, month, kind!(params["activity"]))}
  end

  defp kind!(kind) when kind in @kind_values, do: kind
  defp kind!(_param), do: raise(Web.Status.NotFound)

  defp month!(nil, team), do: team |> today() |> Date.beginning_of_month()

  defp month!(<<_year::binary-size(4), "-", _month::binary-size(2)>> = param, _team) do
    case Date.from_iso8601(param <> "-01") do
      {:ok, month} -> month
      {:error, _reason} -> raise Web.Status.NotFound
    end
  end

  defp month!(_param, _team), do: raise(Web.Status.NotFound)

  defp today(team), do: Period.today(Service.Clock.utc_now(), team.timezone)

  defp load(socket, month, kind) do
    team = socket.assigns.current_team
    activities = ActivityCalendar.load(team, month)
    shown = Enum.filter(activities, &of_kind?(&1, kind))
    weeks = ActivityCalendar.weeks(shown, month, today(team), team.timezone)

    assign(socket,
      page_title: "#{Format.month_year_long(month)} · Activities",
      month: month,
      kind: kind,
      tiles: tiles(activities),
      weekdays: weeks |> hd() |> Enum.map(&Format.weekday_short(&1.date)),
      weeks: weeks,
      days: weeks |> List.flatten() |> Enum.reject(&(&1.entries == []))
    )
  end

  defp tiles(activities) do
    for {kind, label, _noun} <- @kinds,
        do: %{kind: kind, label: label, count: Enum.count(activities, &of_kind?(&1, kind))}
  end

  defp of_kind?(_activity, nil), do: true
  defp of_kind?(activity, kind), do: activity.activity_kind == kind

  defp noun(kind), do: @kinds |> List.keyfind!(kind, 0) |> elem(2)

  def render(assigns) do
    ~H"""
    <h1 class="title">Activities</h1>
    <.page_actions id="calendar-actions" primary>
      <:action
        :if={@team_admin?}
        id="activity-add"
        navigate={~p"/teams/#{@current_team}/activities/new"}
      >
        Add activity
      </:action>
      <:action id="activity-table" navigate={~p"/teams/#{@current_team}/activities"}>
        Table
      </:action>
    </.page_actions>

    <.stat_switch id="calendar-switch" label="Activities">
      <:view
        :for={tile <- @tiles}
        id={"calendar-tile-#{tile.kind || "all"}"}
        patch={calendar_path(@current_team, @month, tile.kind)}
        current={tile.kind == @kind}
        count={tile.count}
        marker={tile.kind}
      >
        {tile.label}
      </:view>
    </.stat_switch>

    <nav class="cal-nav" aria-label="Months">
      <.a id="month-before" patch={calendar_path(@current_team, Date.shift(@month, month: -1), @kind)}><.icon
        name="chevron-left"
        size={:sm}
      /><.month_name month={Date.shift(@month, month: -1)} shown={@month} /></.a>
      <h2 class="heading mb-0">{Format.month_year_long(@month)}</h2>
      <.a id="month-after" patch={calendar_path(@current_team, Date.shift(@month, month: 1), @kind)}><.month_name
        month={Date.shift(@month, month: 1)}
        shown={@month}
      /><.icon
        name="chevron-right"
        size={:sm}
      /></.a>
    </nav>

    <div id="calendar-grid" class="cal max-md:hidden">
      <div :for={weekday <- @weekdays} class="cal-head">{weekday}</div>
      <%= for week <- @weeks, day <- week do %>
        <div
          id={"cal-#{day.date}"}
          class={["cal-day", !day.in_month? && "is-other", day.today? && "is-today"]}
        >
          <span class="cal-num" aria-current={day.today? && "date"}>{day.date.day}</span>
          <.activity_link
            :for={entry <- day.entries}
            id={"cal-#{day.date}-#{entry.activity.id}"}
            team={@current_team}
            entry={entry}
          />
        </div>
      <% end %>
    </div>

    <div id="calendar-phone" class="md:hidden">
      <div id="dots" class="dots" phx-hook="DayScroll">
        <div :for={weekday <- @weekdays} class="dots-head" aria-hidden="true">
          {String.first(weekday)}
        </div>
        <%= for week <- @weeks, day <- week do %>
          <.dots_day day={day} />
        <% end %>
      </div>
      <div id="days" class="days">
        <p :if={@days == []} id="days-empty" class="days-empty">
          No {noun(@kind)} in {Format.month_year_long(@month)}.
        </p>
        <div
          :for={day <- @days}
          id={"day-#{day.date}"}
          class={["days-row", day.today? && "is-today"]}
        >
          <div class="days-date" aria-current={day.today? && "date"}>
            {Format.weekday_short(day.date)} <b>{day.date.day}</b>
          </div>
          <div>
            <.activity_link
              :for={entry <- day.entries}
              id={"day-#{day.date}-#{entry.activity.id}"}
              team={@current_team}
              entry={entry}
            />
          </div>
        </div>
      </div>
    </div>
    """
  end

  attr :month, Date, required: true
  attr :shown, Date, required: true

  # Short on a phone, where a screen reader still gets the full name.
  defp month_name(assigns) do
    ~H"""
    <span class="md:hidden" aria-hidden="true">{Format.month_short(@month)}</span><span class="max-md:sr-only">{Format.month_in_year(
      @month,
      @shown
    )}</span>
    """
  end

  attr :day, :map, required: true

  defp dots_day(%{day: %{entries: []}} = assigns) do
    ~H"""
    <div
      id={"dots-#{@day.date}"}
      class={["dots-day", !@day.in_month? && "is-other", @day.today? && "is-today"]}
      aria-current={@day.today? && "date"}
    >
      <span class="dots-num">{@day.date.day}</span>
    </div>
    """
  end

  defp dots_day(assigns) do
    assigns = assign(assigns, :dots, Enum.take(assigns.day.entries, @most_dots))

    ~H"""
    <button
      type="button"
      id={"dots-#{@day.date}"}
      class={["dots-day", @day.today? && "is-today"]}
      data-day={"day-#{@day.date}"}
      aria-label={day_label(@day)}
      aria-current={@day.today? && "date"}
    >
      <span class="dots-num">{@day.date.day}</span>
      <span class="dots-row">
        <span :for={entry <- @dots} class={["dot", "marker-#{entry.activity.activity_kind}"]}></span>
      </span>
    </button>
    """
  end

  attr :id, :string, required: true
  attr :team, :map, required: true
  attr :entry, :map, required: true

  # The kind is the colour of the square, so a screen reader gets its word.
  defp activity_link(%{entry: %{activity: activity}} = assigns) do
    assigns = assign(assigns, :activity, activity)

    ~H"""
    <.a
      kind={:custom}
      id={@id}
      navigate={~p"/teams/#{@team}/activities/#{@activity.id}"}
      class={["cal-act", "marker-#{@activity.activity_kind}", !@entry.first? && "is-later"]}
      title={tip(@activity, @team)}
    ><span class="sr-only">{String.capitalize(@activity.activity_kind)}</span>
    <span :if={@entry.first?} class="cal-time">{Format.time_short(
      @activity.started_at,
      @team.timezone
    )}</span>
    {@activity.title}</.a>
    """
  end

  defp tip(activity, team),
    do:
      "#{activity.title} · #{Format.datetime_range(activity.started_at, activity.finished_at, team.timezone)}"

  defp day_label(%{date: date, entries: entries}) do
    count = entries |> length() |> Format.count(one: "1 activity", many: "%d activities")
    "#{Format.date_short(date)}, #{count}"
  end

  defp calendar_path(team, month, kind) do
    month = Calendar.strftime(month, "%Y-%m")
    query = if kind, do: %{month: month, activity: kind}, else: %{month: month}
    ~p"/teams/#{team}/activities/calendar?#{query}"
  end

  # A burst of replies after an Ask is one reload (#1183).
  def handle_info({:activity_changed, _id}, socket), do: {:noreply, reload_soon(socket)}

  def handle_info({:synced, lists}, socket) do
    if Activity.synced?(lists),
      do: {:noreply, reload_soon(socket)},
      else: {:noreply, socket}
  end

  # The Dashboard's news, on the same team topic.
  def handle_info({:team_refreshed, _team}, socket), do: {:noreply, socket}
  def handle_info({:item_files_changed, _item, _model}, socket), do: {:noreply, socket}
  def handle_info(:to_do_changed, socket), do: {:noreply, socket}

  def handle_info(:reload_activities, socket),
    do:
      {:noreply,
       socket |> assign(reload_pending?: false) |> load(socket.assigns.month, socket.assigns.kind)}

  @reload_after Application.compile_env(:sarduty, [__MODULE__, :reload_after_ms], 1000)

  defp reload_soon(%{assigns: %{reload_pending?: true}} = socket), do: socket

  defp reload_soon(socket) do
    Process.send_after(self(), :reload_activities, @reload_after)
    assign(socket, reload_pending?: true)
  end
end
