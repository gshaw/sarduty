defmodule Web.SafetyReportCollectionLive do
  use Web, :live_view_app_layout

  alias App.Model.SafetyReport
  alias App.Model.Team

  # The team's safety reports (#841), /teams/:subdomain/safety-reports, for team admins:
  # reports hold injuries and illness. Step 1 lists the accepted ones, copied from D4H;
  # step 2 adds Waiting, Declined, and Yours, and opens the page to members.
  def mount(_params, _session, socket) do
    team = socket.assigns.current_team
    if !Team.safety_reports?(team), do: raise(Web.Status.NotFound)

    {:ok,
     assign(socket,
       page_title: "Safety reports",
       reports: SafetyReport.accepted(team),
       titles: SafetyReport.titles(team)
     )}
  end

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
    <p class="lead measure">
      Your team's accepted safety reports. Only team admins see them.
    </p>

    <.empty_state
      :if={@reports == []}
      id="safety-reports-empty"
      title="No accepted safety reports"
    >
      A report shows here once it is approved in {@service}.
    </.empty_state>

    <.table
      :if={@reports != []}
      id="safety-reports"
      rows={@reports}
      row_id={&"safety-report-#{&1.id}"}
      class="table-stack"
    >
      <:col :let={report} label="When" class="w-px whitespace-nowrap">
        <.date_cell value={report.starts_at} timezone={@current_team.timezone} />
        <div :if={report.starts_at} class="hint">
          {Service.Format.time_short(report.starts_at, @current_team.timezone)}
        </div>
      </:col>
      <:col :let={report} label="What happened" class="stack-full">
        <.a
          id={"safety-report-#{report.id}-link"}
          navigate={~p"/teams/#{@current_team}/safety-reports/#{report.id}"}
        >{what_happened(report, @titles, @current_team.timezone)}</.a>
        <div class="hint">{category_line(report, @titles)}</div>
      </:col>
      <:col :let={report} label="Activity">
        <.activity_cell :if={report.activity} activity={report.activity} team={@current_team} />
      </:col>
    </.table>
    """
  end
end
