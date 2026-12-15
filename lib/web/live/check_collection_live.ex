defmodule Web.CheckCollectionLive do
  use Web, {:live_view_app_layout, access: :team}

  import Web.Components.StatSwitch

  alias App.Model.Check
  alias App.Model.Checklist
  alias App.Model.EquipmentProblem
  alias App.Model.Standing
  alias App.Model.Team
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

    checklists = if team_admin?, do: Checklist.get_all(team), else: []
    checks = if member, do: Check.for_member(team, member), else: []

    socket
    |> assign(
      page_title: "Checks",
      views: views,
      checklists: checklists,
      covered: Checklist.covered_items_by_id(checklists),
      checks: checks,
      fixing: nil
    )
    |> assign_problems()
    |> then(&{:ok, &1})
  end

  defp assign_problems(%{assigns: %{team_admin?: true}} = socket) do
    %{current_team: team, checklists: checklists, checks: checks} = socket.assigns
    problems = EquipmentProblem.open_for_team(team)

    members =
      problems |> Enum.map(& &1.check.member) |> Enum.reject(&is_nil/1) |> Enum.uniq_by(& &1.id)

    assign(socket,
      problems: problems,
      standings: Standing.by_member(team, members, DateTime.utc_now()),
      counts: %{checklists: length(checklists), problems: length(problems), yours: length(checks)}
    )
  end

  defp assign_problems(socket) do
    assign(socket,
      problems: [],
      standings: %{},
      counts: %{yours: length(socket.assigns.checks)}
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
        <:col :let={checklist} label="Covers" class="w-1/3">
          {CheckText.covers(@covered[checklist.id])}
          <span :if={also = CheckText.covers_also(checklist)} class="hint block">{also}</span>
        </:col>
        <:col :let={checklist} label="How often" class="w-1/6">
          {Checklist.how_often_label(checklist.how_often)}
        </:col>
        <:col :let={checklist} label="Who" class="w-1/6">{Checklist.who(checklist)}</:col>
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
end
