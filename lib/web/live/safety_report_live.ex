defmodule Web.SafetyReportLive do
  use Web, :live_view_app_layout

  import Web.Components.CustomFields, only: [custom_fields_table: 1]
  import Web.Components.OpenInMaps

  alias App.Model.CustomField
  alias App.Model.SafetyReport
  alias App.Model.Team

  # One accepted safety report (#841), /teams/:subdomain/safety-reports/:id, for team
  # admins, on the record layout: its facts beside what happened. Read only in step 1:
  # step 2 adds who wrote it, Change, and Accept for a waiting one.
  def mount(%{"id" => id}, _session, socket) do
    team = socket.assigns.current_team
    if !Team.safety_reports?(team), do: raise(Web.Status.NotFound)

    report = SafetyReport.get_accepted!(team, id)
    titles = SafetyReport.titles(team)
    fields = CustomField.get_all(team.id, "safety_report")
    title = SafetyReport.title(report, titles, team.timezone)

    {:ok,
     assign(socket,
       page_title: title,
       title: title,
       report: report,
       category: SafetyReport.category(report, titles),
       severity: SafetyReport.severity(report, titles),
       field_rows: CustomField.rows(fields, report.custom_values, team.timezone, restricted: true)
     )}
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Safety reports" path={~p"/teams/#{@current_team}/safety-reports"} />
      <:item label={@title} />
    </.breadcrumbs>
    <h1 class="title">{@title}</h1>

    <div class="content-wrapper">
      <aside class="content-1/3">
        <dl id="safety-report-details">
          <dt>Status</dt>
          <dd id="safety-report-status">Accepted</dd>
          <div :if={@report.starts_at}>
            <dt>When</dt>
            <dd id="safety-report-when">
              {Service.Format.datetime_medium(@report.starts_at, @current_team.timezone)}
            </dd>
          </div>
          <div :if={@category}>
            <dt>Category</dt>
            <dd id="safety-report-category">{@category}</dd>
          </div>
          <div :if={@severity}>
            <dt>Severity</dt>
            <dd id="safety-report-severity">{@severity}</dd>
          </div>
          <div :if={@report.activity}>
            <dt>Activity</dt>
            <dd id="safety-report-activity">
              <.a navigate={~p"/teams/#{@current_team}/activities/#{@report.activity.id}"}>{@report.activity.title}</.a>
              <div class="hint">
                <.activity_kind_mark activity={@report.activity} /> {@report.activity.ref_id}
              </div>
            </dd>
          </div>
          <div :if={@report.address || @report.coordinate}>
            <dt>Where</dt>
            <dd id="safety-report-where">
              <span :if={@report.address} class="block">{@report.address}</span>
              <.open_in_maps
                :if={@report.coordinate}
                id="safety-report-maps"
                app={@current_user.maps_app}
                coordinate={@report.coordinate}
              />
            </dd>
          </div>
        </dl>
      </aside>
      <main class="content-2/3">
        <section
          :for={{key, heading, text} <- texts(@report)}
          id={"safety-report-#{key}"}
          class="mb-8"
        >
          <h2 class="heading">{heading}</h2>
          <p class="measure whitespace-pre-line">{text}</p>
        </section>

        <section :if={@field_rows != []} id="safety-report-fields">
          <h2 class="heading">Fields</h2>
          <.custom_fields_table id="safety-report-field-values" rows={@field_rows} />
        </section>
      </main>
    </div>
    """
  end

  # D4H keeps the texts as typed, tags and line breaks included (#841 live test 2), so
  # they're shown as text, never as HTML or Markdown.
  defp texts(report) do
    [
      {"description", "What happened", report.description},
      {"cause", "Cause", report.cause},
      {"measures", "What was done", report.measures}
    ]
    |> Enum.reject(fn {_key, _heading, text} -> text in [nil, ""] end)
  end
end
