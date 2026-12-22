defmodule Web.OnCallLive do
  # Everyone filters the lists: "change" is the filter bar's.
  use Web, {:live_view_app_layout, access: :team, view_events: ["change"]}

  import Web.Components.FilterBar
  import Web.Components.StatSwitch

  alias App.Model.Group
  alias App.Model.GroupMember
  alias App.Model.MemberAwayPeriod
  alias App.Model.OffCallTime
  alias App.Model.OnCall
  alias App.Model.Team
  alias App.ViewData.OnCallPeople
  alias App.ViewModel.OnCallFilterViewModel
  alias Service.Format

  # On call (#1267), /teams/:subdomain/on-call: one page for everyone on the team, while
  # the team has it on (Team.on_call?/1). Who is on call and who is off, and for a member,
  # Yours: their own times. Members see only who is on each list. When someone's answer
  # changes, their note, and that they are away are team admins' and their own.

  def mount(_params, _session, socket) do
    if !Team.on_call?(socket.assigns.current_team), do: raise(Web.Status.NotFound)
    {:ok, assign(socket, page_title: "On call")}
  end

  # A group narrows the two lists, never Yours, so Yours takes none.
  def handle_params(params, _uri, socket) do
    %{current_team: team, current_member: reader, team_admin?: team_admin?} = socket.assigns
    now = DateTime.utc_now()
    people = OnCallPeople.load(team, now, team_admin?)
    yours = reader && Enum.find_value(people, &(&1.member.id == reader.id && &1.on_call))
    views = views(team_admin?, yours)
    view = view!(views, params["view"])
    filter = if view == :yours, do: %{}, else: params

    socket
    |> assign(now: now, yours: yours, views: views, view: view)
    |> assign_lists(people, OnCallFilterViewModel.validate(filter))
    |> then(&{:noreply, &1})
  end

  defp assign_lists(socket, people, filter) do
    %{current_team: team, now: now, view: view, yours: yours} = socket.assigns
    {on, off} = people |> in_group(team, filter.group) |> Enum.split_with(& &1.on_call.on?)

    assign(socket,
      filter: filter,
      form: to_form(%{"group" => filter.group}, as: "form"),
      groups: Group.kinds(team),
      rows: if(view == :off, do: off, else: on),
      counts: %{on: length(on), off: length(off), yours: yours && yours.count},
      until_fit: people |> Enum.map(&until(&1.on_call.until, now, team)) |> Enum.uniq()
    )
  end

  defp in_group(people, _team, nil), do: people

  defp in_group(people, team, group_id) do
    ids = GroupMember.member_ids(team.id, group_id)
    Enum.filter(people, &MapSet.member?(ids, &1.member.id))
  end

  # The tiles, in order, and the one the page opens on: On call for a team admin, Yours for
  # a member.
  defp views(team_admin?, yours) do
    views = [on: "On call", off: "Off call"] ++ if(yours, do: [yours: "Yours"], else: [])
    %{tiles: views, first: if(yours && !team_admin?, do: :yours, else: :on)}
  end

  defp view!(views, nil), do: views.first

  defp view!(views, wanted) do
    views.tiles |> Keyword.keys() |> Enum.find(&(Atom.to_string(&1) == wanted)) ||
      raise Web.Status.NotFound
  end

  defp view_path(team, views, view, filter \\ %OnCallFilterViewModel{}) do
    group = if view != :yours, do: filter.group

    params =
      for {key, value} <- [view: view != views.first && view, group: group],
          value,
          do: {key, value}

    ~p"/teams/#{team}/on-call?#{params}"
  end

  def render(assigns) do
    ~H"""
    <h1 class="title">On call</h1>
    <p class="lead measure" id="on-call-lead">
      <%= if @yours && @yours.starts_off? do %>
        You are off call unless you add on call time in {@service}.
      <% else %>
        Members are on call unless they add off call time.
      <% end %>
    </p>

    <.stat_switch id="on-call-switch" label="On call">
      <:view
        :for={{view, label} <- @views.tiles}
        id={"on-call-view-#{view}"}
        patch={view_path(@current_team, @views, view, @filter)}
        current={@view == view}
        count={@counts[view]}
      >
        {label}
      </:view>
    </.stat_switch>

    <.yours :if={@view == :yours} on_call={@yours} now={@now} team={@current_team} />

    <%= if @view != :yours do %>
      <.filter_bar
        :if={@groups != []}
        for={@form}
        id="on-call-filter"
        count={Format.count(length(@rows), one: "%d member", many: "%d members")}
        repeats
        clear={view_path(@current_team, @views, @view)}
        path_fn={fn _group_off -> view_path(@current_team, @views, @view) end}
      >
        <:filter
          field={@form[:group]}
          label="Group"
          type="combobox"
          options={@groups}
          default=""
        />
      </.filter_bar>

      <.empty_state :if={@rows == []} id={"nobody-#{@view}-call"} title={empty_title(@view, @filter)}>
        {empty_text(@view, @filter)}
      </.empty_state>

      <.row_count count={length(@rows)} noun="members" id="on-call-count" />
      <.table
        :if={@rows != []}
        id="on-call-members"
        rows={@rows}
        row_id={&"on-call-member-#{&1.member.id}"}
        class="table-striped table-stack"
      >
        <:col :let={row} label="Member" class="stack-title">
          <.member_cell
            member={row.member}
            team={@current_team}
            standing={row.standing}
            id={"on-call-member-#{row.member.id}-badge"}
            you={@current_member != nil and row.member.id == @current_member.id}
          />
        </:col>
        <:col
          :let={row}
          label="Role"
          class={if @team_admin? and @view == :off, do: "w-1/4", else: "w-1/2"}
        >
          {row.member.position}
        </:col>
        <:col :let={row} :if={@team_admin?} label="Until" fit={@until_fit} class="stack-optional">
          <span :if={row.on_call.until}>{until(row.on_call.until, @now, @current_team)}</span>
        </:col>
        <:col
          :let={row}
          :if={@team_admin? and @view == :off}
          label="Note"
          class="w-1/4 stack-optional"
        >
          <span :if={row.on_call.note}>{row.on_call.note}</span>
        </:col>
      </.table>
    <% end %>
    """
  end

  attr :on_call, OnCall, required: true
  attr :now, :any, required: true
  attr :team, Team, required: true

  defp yours(assigns) do
    ~H"""
    <section class="mt-8" id="on-call-now">
      <h2 class="heading">Now</h2>
      <p class="text-lg font-semibold mb-0">{now_text(@on_call, @now, @team)}</p>
      <p :if={@on_call.note} class="hint" id="on-call-now-note">{@on_call.note}</p>
      <p :if={@on_call.away?} class="hint" id="on-call-now-away">
        You are away. Back early? Tell a team admin.
      </p>
    </section>

    <section class="mt-8" id="on-call-upcoming">
      <h2 class="heading">Upcoming {word(@on_call)} call</h2>
      <p :if={@on_call.upcoming == []} class="text-text-muted">
        No upcoming {word(@on_call)} call times.
      </p>
      <.row_count count={length(@on_call.upcoming)} noun="times" />
      <.table
        :if={@on_call.upcoming != []}
        id="on-call-times"
        rows={@on_call.upcoming}
        class="table-striped table-stack"
      >
        <:col :let={time} label="When" class="stack-title w-1/2">{when_text(time, @now, @team)}</:col>
        <:col :let={time} label="Note" class="stack-optional">
          <span :if={note(time)}>{note(time)}</span>
        </:col>
      </.table>
    </section>
    """
  end

  defp word(%OnCall{starts_off?: true}), do: "on"
  defp word(%OnCall{}), do: "off"

  defp now_text(%OnCall{on?: on?, until: until}, now, team) do
    call = if on?, do: "On call", else: "Off call"
    if until, do: "#{call} until #{until(until, now, team)}", else: call
  end

  defp until(nil, _now, _team), do: nil
  defp until(%Date{} = last_day, _now, _team), do: Format.date_medium(last_day)
  defp until(at, now, team), do: Format.datetime_coming_up(at, now, team.timezone)

  defp when_text(%OffCallTime{} = time, now, team),
    do: Format.datetime_range_coming_up(time.starts_at, time.ends_at, now, team.timezone)

  defp when_text(%MemberAwayPeriod{} = period, _now, _team),
    do: Format.date_medium_span(period.starts_on, period.ends_on)

  defp note(%OffCallTime{note: note}), do: note
  # The reason is team admins' own record.
  defp note(%MemberAwayPeriod{}), do: "You will be away."

  defp empty_title(_view, %{group: group}) when group != nil, do: "No members match"
  defp empty_title(:on, _filter), do: "No members are on call"
  defp empty_title(:off, _filter), do: "No members are off call"

  defp empty_text(_view, %{group: group}) when group != nil, do: "Change the filter."
  defp empty_text(:on, _filter), do: "A member shows here while they are on call."
  defp empty_text(:off, _filter), do: "A member shows here while they are off call."

  def handle_event("change", %{"form" => form}, socket) do
    %{current_team: team, views: views, view: view} = socket.assigns
    filter = OnCallFilterViewModel.validate(form)
    {:noreply, push_patch(socket, to: view_path(team, views, view, filter), replace: true)}
  end
end
