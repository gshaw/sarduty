defmodule Web.CheckCollectionLive do
  use Web, {:live_view_app_layout, access: :team}

  import Web.Components.StatSwitch

  alias App.Model.Check
  alias App.Model.Checklist
  alias App.Model.EquipmentProblem
  alias App.Model.Standing
  alias App.Model.Team
  alias App.ViewData.CheckDue
  alias Service.Format
  alias Web.CheckText
  alias Web.Components.Reply
  alias Web.MarkFixed

  # Checks (#407), /teams/:subdomain/checks: one page for everyone on the team, like
  # Chores (#645). Team admins get the team's checklists and its open problems, each
  # with Mark fixed; anyone with an own member gets Yours, the checks they saved. A view
  # the reader doesn't get is not found. See docs/checklists.md.
  def mount(_params, _session, socket) do
    %{current_team: team, team_admin?: team_admin?} = socket.assigns
    if !Team.checklists?(team), do: raise(Web.Status.NotFound)
    member = Reply.replier(socket.assigns, DateTime.utc_now())

    views =
      if(team_admin?, do: [checklists: "Checklists", problems: "Problems"], else: []) ++
        if(member, do: [yours: "Yours"], else: [])

    if views == [], do: raise(Web.Status.NotFound)

    now = DateTime.utc_now()
    checklists = if team_admin?, do: Checklist.get_all(team), else: []
    checks = if member, do: Check.for_member(team, member), else: []

    socket
    |> assign(
      page_title: "Checks",
      views: views,
      today: Service.Period.today(now, team.timezone),
      checklists: checklists,
      due: CheckDue.load(team, checklists, now),
      due_for_you: if(member, do: CheckDue.due_now_for(team, member, now), else: []),
      checks: checks,
      fixing: nil
    )
    |> assign_problems()
    |> then(&{:ok, &1})
  end

  defp assign_problems(%{assigns: %{team_admin?: true}} = socket) do
    %{current_team: team, checklists: checklists} = socket.assigns
    problems = EquipmentProblem.open_for_team(team)

    members =
      problems |> Enum.map(& &1.check.member) |> Enum.reject(&is_nil/1) |> Enum.uniq_by(& &1.id)

    assign(socket,
      problems: problems,
      standings: Standing.by_member(team, members, DateTime.utc_now()),
      counts: %{
        checklists: length(checklists),
        problems: length(problems),
        yours: length(socket.assigns.due_for_you)
      }
    )
  end

  defp assign_problems(socket) do
    assign(socket,
      problems: [],
      standings: %{},
      counts: %{yours: length(socket.assigns.due_for_you)}
    )
  end

  def handle_event("ask-fix", %{"id" => id}, socket), do: {:noreply, MarkFixed.ask(socket, id)}
  def handle_event("cancel-fix", _params, socket), do: {:noreply, MarkFixed.cancel(socket)}

  def handle_event("mark-fixed", params, socket) do
    socket = MarkFixed.answer(socket, params)
    {:noreply, assign_problems(socket)}
  end

  def handle_params(params, _uri, socket) do
    {:noreply, assign(socket, :view, view!(socket.assigns.views, params["view"]))}
  end

  defp view!([{first, _label} | _rest] = views, wanted) do
    wanted = wanted || Atom.to_string(first)

    views |> Keyword.keys() |> Enum.find(&(Atom.to_string(&1) == wanted)) ||
      raise Web.Status.NotFound
  end

  defp view_path(team, :checklists), do: ~p"/teams/#{team}/checks?view=checklists"
  defp view_path(team, :problems), do: ~p"/teams/#{team}/checks?view=problems"
  defp view_path(team, :yours), do: ~p"/teams/#{team}/checks?view=yours"

  def render(assigns) do
    ~H"""
    <h1 class="title">Checks</h1>
    <p class="lead measure">
      Checklists for equipment, run on a phone from the sticker on each item. A problem stays here until a team admin marks it fixed.
    </p>
    <.page_actions :if={@team_admin?} id="checks-actions" primary>
      <:action id="checklist-add" navigate={~p"/teams/#{@current_team}/checks/new"}>
        Add checklist
      </:action>
      <:action id="checks-print-stickers" href={~p"/teams/#{@current_team}/checks/stickers/pdf"}>
        Print stickers
      </:action>
      <:action id="checks-report" navigate={~p"/teams/#{@current_team}/reports/checks-done"}>
        Checks done
      </:action>
    </.page_actions>

    <.stat_switch :if={length(@views) > 1} id="checks-switch" label="Checks">
      <:view
        :for={{view, label} <- @views}
        id={"checks-view-#{view}"}
        patch={view_path(@current_team, view)}
        current={@view == view}
        count={Map.fetch!(@counts, view)}
      >
        {label}
      </:view>
    </.stat_switch>

    <section :if={@view == :checklists} id="checklists">
      <p :if={@checklists == []} id="no-checklists" class="hint">No checklists yet.</p>
      <p :if={@checklists != []} id="strip-key" class="hint">
        Last 12 weeks, oldest first: green checked, red found a problem, amber missed a check that was due, grey nothing due.
      </p>
      <.row_count count={length(@checklists)} noun="checklists" />
      <.table
        :if={@checklists != []}
        id="checklists-table"
        rows={@checklists}
        row_id={&"checklist-#{&1.id}"}
        class="table-striped table-stack"
      >
        <:col :let={checklist} label="Checklist" class="stack-title">
          <.a navigate={~p"/teams/#{@current_team}/checks/#{checklist.id}"}>{checklist.name}</.a>
        </:col>
        <:col :let={checklist} label="Covers" class="w-1/4">
          {CheckText.covers(Enum.map(@due[checklist.id].items, & &1.item))}
          <span :if={also = CheckText.covers_also(checklist)} class="hint block">{also}</span>
        </:col>
        <:col :let={checklist} label="How often" class="w-1/6">
          {Checklist.how_often_label(checklist.how_often)}
        </:col>
        <:col :let={checklist} label="Who" class="w-1/6">{Checklist.who(checklist)}</:col>
        <:col :let={checklist} label="Last 12 weeks" class="w-px whitespace-nowrap">
          <.strip id={"strip-#{checklist.id}"} weeks={@due[checklist.id].strip} today={@today} />
        </:col>
        <:col :let={checklist} label="Next due" class="w-1/6">
          {CheckText.next_due(@due[checklist.id], checklist, @today)}
        </:col>
      </.table>
    </section>

    <section :if={@view == :problems} id="problems">
      <p :if={@problems == []} id="no-problems" class="hint">No open problems.</p>
      <.row_count count={length(@problems)} noun="problems" />
      <.table
        :if={@problems != []}
        id="problems-table"
        rows={@problems}
        row_id={&"problem-#{&1.id}"}
        class="table-striped table-stack"
      >
        <:col :let={problem} label="Item" class="w-1/4">
          <.item_cell item={problem.equipment_item} team={@current_team} />
        </:col>
        <:col :let={problem} label="Problem" class="stack-title">
          <.a navigate={
            ~p"/teams/#{@current_team}/equipment/#{problem.equipment_item_id}/checks/#{problem.check_id}"
          }>{problem.line_text}</.a>
          <span class="hint block">{problem.note}</span>
        </:col>
        <:col :let={problem} label="Date" fit={date_fit(@current_team.timezone)}>
          <.date_cell value={problem.inserted_at} timezone={@current_team.timezone} />
        </:col>
        <:col :let={problem} label="Member" class="w-1/6">
          <.member_cell
            :if={problem.check.member}
            member={problem.check.member}
            team={@current_team}
            standing={@standings[problem.check.member.id]}
          />
        </:col>
        <:col :let={problem} label="" align="right" class="w-px whitespace-nowrap">
          <.button
            id={"problem-#{problem.id}-fix"}
            size={:sm}
            phx-click="ask-fix"
            phx-value-id={problem.id}
            phx-disable-with="Reading…"
          >
            Mark fixed
          </.button>
        </:col>
      </.table>
      <MarkFixed.dialog fixing={@fixing} />
    </section>

    <section :if={@view == :yours} id="due-for-you" class="mb-8">
      <h2 class="heading">Due for you</h2>
      <p :if={@due_for_you == []} id="nothing-due" class="hint">Nothing is due for you.</p>
      <.row_count count={length(@due_for_you)} noun="checks" />
      <.table
        :if={@due_for_you != []}
        id="due-for-you-table"
        rows={@due_for_you}
        row_id={&"due-#{&1.checklist.id}-#{&1.item.id}"}
        class="table-striped table-stack"
      >
        <:col :let={due} label="Checklist" class="stack-title">
          <.a navigate={
            ~p"/teams/#{@current_team}/equipment/#{due.item.id}/checks/new?#{[checklist: due.checklist.id]}"
          }>{due.checklist.name}</.a>
        </:col>
        <:col :let={due} label="Item" class="w-1/3">
          <.item_cell item={due.item} team={@current_team} />
        </:col>
        <:col :let={due} label="Due" class="w-1/6">{Format.due_day(due.due, @today)}</:col>
      </.table>
    </section>

    <section :if={@view == :yours} id="your-checks">
      <h2 class="heading">Your checks</h2>
      <p :if={@checks == []} id="no-checks" class="hint">No checks yet.</p>
      <.row_count count={length(@checks)} noun="checks" />
      <.table
        :if={@checks != []}
        id="your-checks-table"
        rows={@checks}
        row_id={&"check-#{&1.id}"}
        class="table-striped table-stack"
      >
        <:col :let={check} label="Date" fit={date_fit(@current_team.timezone)}>
          <.date_cell value={check.inserted_at} timezone={@current_team.timezone} />
        </:col>
        <:col :let={check} label="Checklist" class="stack-title">
          <.a navigate={
            ~p"/teams/#{@current_team}/equipment/#{check.equipment_item_id}/checks/#{check.id}"
          }>{check.checklist_name}</.a>
        </:col>
        <:col :let={check} label="Item" class="w-1/3">
          <.item_cell item={check.equipment_item} team={@current_team} />
        </:col>
        <:col :let={check} label="Result" class="w-1/6">{CheckText.result(check)}</:col>
      </.table>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :weeks, :list, required: true, doc: "Checklist.strip/4's"
  attr :today, :any, required: true

  defp strip(assigns) do
    ~H"""
    <ul id={@id} class="flex gap-1" aria-label="Last 12 weeks">
      <li
        :for={week <- @weeks}
        class={["block w-3 h-3", week_class(week.state)]}
        title={CheckText.week_label(week, @today)}
        data-state={week.state}
      >
        <span class="sr-only">{CheckText.week_label(week, @today)}</span>
      </li>
    </ul>
    """
  end

  defp week_class(:red), do: "bg-danger"
  defp week_class(:amber), do: "bg-warning"
  defp week_class(:green), do: "bg-success"
  defp week_class(:grey), do: "bg-border"
end
