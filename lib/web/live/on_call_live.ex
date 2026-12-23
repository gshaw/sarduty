defmodule Web.OnCallLive do
  use Web,
      {:live_view_app_layout,
       access: :team, view_events: ["change"], member_events: ["end-off-call"]}

  import Web.Components.FilterBar
  import Web.Components.OffCall
  import Web.Components.StatSwitch

  alias App.Model.Group
  alias App.Model.GroupMember
  alias App.Model.MemberAwayPeriod
  alias App.Model.OffCallTime
  alias App.Model.OnCall
  alias App.Model.Team
  alias App.Operation.EndOffCall
  alias App.Repo
  alias App.ViewData.OffCallTimes
  alias App.ViewData.OnCallPeople
  alias App.ViewModel.OnCallFilterViewModel
  alias Service.Format
  alias Web.OnCallText

  def mount(_params, _session, socket) do
    if !Team.on_call?(socket.assigns.current_team), do: raise(Web.Status.NotFound)
    {:ok, assign(socket, page_title: "On call")}
  end

  def handle_params(params, _uri, socket) do
    %{current_team: team, team_admin?: team_admin?} = socket.assigns
    now = DateTime.utc_now()
    people = OnCallPeople.load(team, now, team_admin?)
    socket = socket |> assign(now: now) |> assign_reader(people)
    view = view!(socket.assigns.views, params["view"])
    filter = if view == :yours, do: %{}, else: params

    socket
    |> assign(view: view)
    |> assign_waiting()
    |> assign_lists(people, OnCallFilterViewModel.validate(filter))
    |> then(&{:noreply, &1})
  end

  defp assign_reader(socket, people) do
    %{current_team: team, current_member: reader, team_admin?: team_admin?} = socket.assigns
    yours = reader && Enum.find_value(people, &(&1.member.id == reader.id && &1.on_call))

    can_add? =
      team_admin? or (reader != nil and OnCall.can_have?(team, reader, socket.assigns.now))

    assign(socket, yours: yours, views: views(team_admin?, yours), can_add?: can_add?)
  end

  defp assign_waiting(%{assigns: %{view: :yours} = assigns} = socket) do
    waiting = OffCallTimes.waiting(assigns.current_team, assigns.current_member, assigns.now)
    assign(socket, waiting: waiting)
  end

  defp assign_waiting(socket), do: assign(socket, waiting: nil)

  defp assign_lists(socket, people, filter) do
    %{current_team: team, now: now, view: view, yours: yours} = socket.assigns
    {on, off} = people |> in_group(team, filter.group) |> Enum.split_with(& &1.on_call.on?)

    assign(socket,
      filter: filter,
      form: to_form(%{"group" => filter.group}, as: "form"),
      groups: Group.kinds(team),
      rows: if(view == :off, do: off, else: on),
      counts: %{on: length(on), off: length(off), yours: yours && yours.count},
      until_fit: people |> Enum.map(&OnCallText.until(&1.on_call.until, now, team)) |> Enum.uniq()
    )
  end

  defp in_group(people, _team, nil), do: people

  defp in_group(people, team, group_id) do
    ids = GroupMember.member_ids(team.id, group_id)
    Enum.filter(people, &MapSet.member?(ids, &1.member.id))
  end

  defp views(team_admin?, yours) do
    views = [on: "On call", off: "Off call"] ++ if(yours, do: [yours: "Yours"], else: [])
    %{tiles: views, first: if(yours && !team_admin?, do: :yours, else: :on)}
  end

  defp view!(views, nil), do: views.first

  defp view!(views, wanted) do
    views.tiles |> Keyword.keys() |> Enum.find(&(Atom.to_string(&1) == wanted)) ||
      raise Web.Status.NotFound
  end

  defp view_path(team, views, view, filter \\ %OnCallFilterViewModel{}),
    do: ~p"/teams/#{team}/on-call?#{query(views, view, filter)}"

  defp query(views, view, filter) do
    OnCallFilterViewModel.query(%{
      filter
      | view: if(view != views.first, do: view),
        group: if(view != :yours, do: filter.group)
    })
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

    <.page_actions id="on-call-actions" primary>
      <:action
        :if={@can_add?}
        id="on-call-add"
        navigate={~p"/teams/#{@current_team}/on-call/new?#{query(@views, @view, @filter)}"}
      >
        Add off call
      </:action>
    </.page_actions>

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

    <.yours
      :if={@view == :yours}
      on_call={@yours}
      waiting={@waiting}
      now={@now}
      team={@current_team}
      service={@service}
      read_only?={@viewing_as != nil}
    />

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
          <span :if={row.on_call.until}>
            {OnCallText.until(row.on_call.until, @now, @current_team)}
          </span>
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
  attr :waiting, :map, required: true, doc: "an App.Operation.MatchOffCall.Waiting"
  attr :now, :any, required: true
  attr :team, Team, required: true
  attr :service, :string, required: true
  attr :read_only?, :boolean, required: true

  defp yours(assigns) do
    ~H"""
    <section class="mt-8" id="on-call-now">
      <h2 class="heading">Now</h2>
      <p class="text-lg font-semibold mb-0">{OnCallText.state(@on_call, @now, @team)}</p>
      <p :if={@on_call.note} class="hint" id="on-call-now-note">{@on_call.note}</p>
      <p :if={now_waits?(@on_call, @waiting)} class="hint" id="on-call-now-waiting">
        {OnCallText.missing(@service)}
      </p>
      <p :if={@on_call.away?} class="hint" id="on-call-now-away">
        You are away. Back early? Tell a team admin.
      </p>
      <.page_actions id="on-call-now-actions" class="mt-4">
        <:action
          :if={OnCall.can_end?(@on_call)}
          id="end-off-call"
          phx-click="end-off-call"
          phx-disable-with="Ending…"
          data-confirm={OnCallText.end_question(@on_call, :you)}
          disabled={@read_only?}
        >
          End off call
        </:action>
      </.page_actions>
    </section>

    <section class="mt-8" id="on-call-upcoming">
      <h2 class="heading">Upcoming {word(@on_call)} call</h2>
      <p :if={@on_call.upcoming == [] and @waiting.still == []} class="text-text-muted">
        No upcoming {word(@on_call)} call times.
      </p>
      <.row_count count={length(@on_call.upcoming)} noun="times" />
      <.table
        :if={@on_call.upcoming != [] or @waiting.still != []}
        id="on-call-times"
        rows={@on_call.upcoming ++ @waiting.still}
        class="table-striped table-stack"
      >
        <:col :let={time} label="When" class="stack-title w-1/2">
          {OnCallText.when_text(time, @now, @team)}
          <.waiting_hint
            :if={not is_struct(time, MemberAwayPeriod)}
            time={time}
            waiting={@waiting}
            service={@service}
          />
        </:col>
        <:col :let={time} label="Note" class="stack-optional">
          <span :if={note(time)}>{note(time)}</span>
        </:col>
        <:col
          :let={time}
          :if={not @on_call.starts_off?}
          label=""
          class="stack-optional w-px whitespace-nowrap"
        >
          <%= case time do %>
            <% %OffCallTime{d4h_repeat_id: nil} -> %>
              <.a
                id={"change-off-call-#{time.id}"}
                navigate={~p"/teams/#{@team}/on-call/#{time.id}/edit"}
              >Change</.a>
            <% %OffCallTime{} -> %>
              <span class="text-text-muted">{OnCallText.change_there(@service)}</span>
            <% _away_or_still -> %>
          <% end %>
        </:col>
      </.table>
    </section>
    """
  end

  # Their times that cover now: an away period's line is on the Standing tab, for the team
  # admins who can end it.
  defp now_waits?(on_call, waiting),
    do: Enum.any?(on_call.covering, &MapSet.member?(waiting.times, &1.id))

  defp word(%OnCall{starts_off?: true}), do: "on"
  defp word(%OnCall{}), do: "off"

  defp note(%OffCallTime{note: note}), do: note
  # The reason is team admins' own record.
  defp note(%MemberAwayPeriod{}), do: "You will be away."
  defp note(_only_in_d4h), do: nil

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

  def handle_event("end-off-call", _params, socket) do
    %{current_team: team, current_member: member, current_user: user} = socket.assigns

    socket =
      case EndOffCall.call(team, member.id, member, user) do
        {:ok, _on_call} -> put_flash(socket, :info, "Off call ended.")
        {:error, reason} -> put_flash(socket, :error, OnCall.refusal(reason, member))
      end

    {:noreply, reload(socket)}
  end

  # Turned off while the page was open, it is gone.
  defp reload(socket) do
    %{current_team: team, view: view, views: views} = socket.assigns

    if team |> Repo.reload!() |> Team.on_call?(),
      do: push_patch(socket, to: view_path(team, views, view)),
      else: push_navigate(socket, to: ~p"/teams/#{team}")
  end
end
