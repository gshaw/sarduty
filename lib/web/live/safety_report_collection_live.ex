defmodule Web.SafetyReportCollectionLive do
  use Web, {:live_view_app_layout, access: :team, member_events: ["delete"]}

  import Web.Components.StatSwitch

  alias App.Accounts.User
  alias App.Model.Member
  alias App.Model.SafetyReport
  alias App.Model.SafetyReportField
  alias App.Model.Standing
  alias App.Model.Team
  alias App.Operation.SaveSafetyReport
  alias Web.SafetyReportText

  # Safety reports (#841), /teams/:subdomain/safety-reports: one page for everyone on the
  # team. Anyone who is a member writes reports here and sees their own, Yours, with what
  # a team admin decided. Team admins also get the team's by status: Waiting, oldest
  # first, each accepted on its own page since each has its own questions, so no boxes and
  # no Accept all. A member sees only their own: reports hold injuries and illness.
  @team_views [waiting: "Waiting", accepted: "Accepted", declined: "Declined"]

  def mount(_params, _session, socket) do
    %{current_team: team, current_member: member, team_admin?: team_admin?} = socket.assigns
    if !Team.safety_reports?(team), do: raise(Web.Status.NotFound)
    writer = SaveSafetyReport.writer(team, member, team_admin?, socket.assigns.current_user)

    views =
      if(team_admin?, do: @team_views, else: []) ++
        if writer, do: [yours: "Yours"], else: []

    {:ok, assign(socket, page_title: "Safety reports", views: views, writer: writer)}
  end

  def handle_params(params, _uri, socket) do
    view = view!(socket.assigns.views, params["view"])
    {:noreply, socket |> assign(view: view) |> load()}
  end

  defp view!(views, nil), do: views |> hd() |> elem(0)

  defp view!(views, wanted) do
    views |> Keyword.keys() |> Enum.find(&(Atom.to_string(&1) == wanted)) ||
      raise Web.Status.NotFound
  end

  defp load(socket) do
    %{current_team: team, writer: member, view: view} = socket.assigns

    reports =
      if view == :yours,
        do: SafetyReport.get_all_for_member(member),
        else: SafetyReport.get_all_for_team(team, view)

    members = for %{member: %{} = member} <- reports, do: member

    assign(socket,
      reports: reports,
      deciders: deciders(team, reports),
      counts: SafetyReport.count_by_status(team, member),
      titles: SafetyReport.titles(team),
      fields: SafetyReportField.get_all(team.id),
      standings:
        if(view == :yours, do: %{}, else: Standing.by_member(team, members, DateTime.utc_now()))
    )
  end

  @doc "The Safety reports page showing `view`: a status, or `:yours`."
  def view_path(team, :waiting), do: ~p"/teams/#{team}/safety-reports"
  def view_path(team, view), do: ~p"/teams/#{team}/safety-reports?#{[view: view]}"

  @doc "A report's description cut for the list, or its title when it has none."
  def what_happened(%SafetyReport{description: nil} = report, titles, timezone),
    do: SafetyReport.title(report, titles, timezone)

  def what_happened(%SafetyReport{description: text}, _titles, _timezone),
    do: Service.StringHelpers.truncate(text, max_length: 80)

  @doc ~s(Its category and severity, as "Near Miss · Minor", leaving out what D4H no longer lists.)
  def category_line(report, titles) do
    [SafetyReport.category(report, titles), SafetyReport.severity(report, titles)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  def render(assigns) do
    ~H"""
    <h1 class="title">Safety reports</h1>
    <p :if={@team_admin?} class="lead measure">
      Accepting a report sends it to {@service} with its photos. Only team admins and the member who wrote it see a report.
    </p>
    <p :if={!@team_admin?} class="lead measure">
      Tell team admins when someone is hurt or ill, something is lost or damaged, or something nearly goes wrong. Only you and team admins see your reports.
    </p>
    <.page_actions id="safety-reports-actions">
      <:add :if={@writer}>
        <.button
          id="safety-report-write"
          variant={:success}
          navigate={~p"/teams/#{@current_team}/safety-reports/new"}
        >
          Write report
        </.button>
      </:add>
    </.page_actions>

    <.stat_switch :if={@team_admin?} id="safety-reports-switch" label="Safety reports">
      <:view
        :for={{view, label} <- @views}
        id={"safety-reports-view-#{view}"}
        patch={view_path(@current_team, view)}
        current={@view == view}
        count={Map.fetch!(@counts, view)}
      >
        {label}
      </:view>
    </.stat_switch>

    <.empty_state
      :if={@reports == []}
      id={"no-#{@view}-safety-reports"}
      title={empty_title(@view)}
    >
      {empty_text(@view, @service)}
    </.empty_state>

    <p :if={@reports != [] and @view == :waiting} class="hint mb-4">
      Open a report to check it, then accept or decline it.
    </p>

    <.table
      :if={@reports != [] and @view != :yours}
      id={"#{@view}-safety-reports"}
      rows={@reports}
      row_id={&"safety-report-#{&1.id}"}
      class="table-stack"
    >
      <:col :let={report} label="Member" class="stack-title w-1/6">
        <.member_cell
          :if={report.member}
          member={report.member}
          team={@current_team}
          standing={@standings[report.member.id]}
          id={"safety-report-#{report.id}-member"}
          you={SafetyReport.own?(report, @writer)}
        />
        <div :if={!report.member} id={"safety-report-#{report.id}-reporter"}>
          <%= if name = SafetyReportField.reporter_name(report, @fields) do %>
            {name}
          <% else %>
            <span class="hint">Written in {@service}</span>
          <% end %>
        </div>
      </:col>
      <:col :let={report} label="When" class="w-1/6">
        <.when_cell report={report} timezone={@current_team.timezone} />
      </:col>
      <:col :let={report} label="What happened" class="stack-full">
        <.a
          id={"safety-report-#{report.id}-link"}
          navigate={~p"/teams/#{@current_team}/safety-reports/#{report.id}"}
        >{what_happened(report, @titles, @current_team.timezone)}</.a>
        <div class="hint">{category_line(report, @titles)}</div>
        <div :if={report.status == :declined} class="hint">
          {SafetyReportText.declined(report, @current_team.timezone)}
        </div>
      </:col>
      <:col :let={report} label="Activity" class="w-1/4">
        <.activity_cell :if={report.activity} activity={report.activity} team={@current_team} />
      </:col>
      <:col :let={report} :if={@view == :accepted} label="Accepted" class="w-1/6">
        <div :if={report.decided_at} id={"safety-report-#{report.id}-accepted"}>
          <.date_cell value={report.decided_at} timezone={@current_team.timezone} />
          <div :if={@deciders[report.decided_by_user_id]} class="hint">
            {@deciders[report.decided_by_user_id]}
          </div>
        </div>
      </:col>
    </.table>

    <.table
      :if={@reports != [] and @view == :yours}
      id="yours-safety-reports"
      rows={@reports}
      row_id={&"safety-report-#{&1.id}"}
      class="table-stack"
    >
      <:col :let={report} label="When" class="w-1/6">
        <.when_cell report={report} timezone={@current_team.timezone} />
      </:col>
      <:col :let={report} label="What happened" class="stack-full">
        <.a
          id={"safety-report-#{report.id}-link"}
          navigate={~p"/teams/#{@current_team}/safety-reports/#{report.id}"}
        >{what_happened(report, @titles, @current_team.timezone)}</.a>
        <div class="hint">{category_line(report, @titles)}</div>
        <div :if={report.status == :declined} class="hint">
          {SafetyReportText.declined(report, @current_team.timezone)}
        </div>
      </:col>
      <:col :let={report} label="Activity" class="w-1/4">
        <.activity_cell
          :if={report.activity}
          activity={report.activity}
          team={@current_team}
          draft={@team_admin?}
        />
      </:col>
      <:col :let={report} label="" class="stack-optional">
        <span class="with-badge">
          <SafetyReportText.status_badge report={report} id={"safety-report-#{report.id}-status"} />
          <.a
            :if={SafetyReport.member_can_change?(report)}
            id={"safety-report-change-#{report.id}"}
            navigate={~p"/teams/#{@current_team}/safety-reports/#{report.id}/edit"}
          >Change</.a>
          <.a
            :if={report.status == :declined}
            id={"safety-report-delete-#{report.id}"}
            href="#"
            phx-click="delete"
            phx-disable-with="Deleting…"
            phx-value-id={report.id}
            data-confirm="Delete this safety report? It cannot be undone."
          >Delete</.a>
        </span>
      </:col>
    </.table>
    """
  end

  # Who accepted each, by the name the team knows them by; D4H keeps nobody for its own.
  defp deciders(team, reports) do
    now = DateTime.utc_now()
    users = for %{decided_by_user: %User{} = user} <- reports, uniq: true, do: user
    Map.new(users, &{&1.id, Member.name_for_user(team, &1, now)})
  end

  attr :report, :map, required: true
  attr :timezone, :string, required: true

  defp when_cell(assigns) do
    ~H"""
    <.date_cell value={@report.starts_at} timezone={@timezone} />
    <div :if={@report.starts_at} class="hint">
      {Service.Format.time_short(@report.starts_at, @timezone)}
    </div>
    """
  end

  defp empty_title(:waiting), do: "No safety reports waiting"
  defp empty_title(:accepted), do: "No accepted safety reports"
  defp empty_title(:declined), do: "No declined safety reports"
  defp empty_title(:yours), do: "No safety reports from you"

  defp empty_text(:waiting, _service), do: "Reports members write show here for you to accept."

  defp empty_text(:accepted, service),
    do: "A report shows here once it is accepted, here or in #{service}."

  defp empty_text(:declined, _service), do: "Reports you decline show here, with the reason."

  defp empty_text(:yours, _service),
    do: "Select Write report when something happens. Your reports show here after you send them."

  def handle_event("delete", %{"id" => id}, socket) do
    member = socket.assigns.writer
    report = SafetyReport.find_for_member!(member, id)

    socket =
      case SaveSafetyReport.delete_own(member, report) do
        :ok ->
          put_flash(socket, :info, "Safety report deleted.")

        {:error, :decided} ->
          put_flash(
            socket,
            :error,
            "This report cannot be deleted. A team admin has accepted it."
          )
      end

    {:noreply, load(socket)}
  end
end
