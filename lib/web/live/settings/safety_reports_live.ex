defmodule Web.Settings.SafetyReportsLive do
  use Web, :live_view_app_layout

  import Web.Components.TeamSettingsTabs

  alias App.Adapter.D4H
  alias App.Model.SafetyReportField
  alias App.Model.Team
  alias App.Operation.SaveSafetyReportFields

  # Who answers each safety report field (#841 step 3),
  # /teams/:subdomain/settings/safety-reports, a Team settings tab while safety reports
  # are on. The fields are D4H's, in its order; three of BCSARA's share one title, so
  # only their order and hints tell them apart.
  def mount(_params, _session, socket) do
    team = socket.assigns.current_team
    if !Team.safety_reports?(team), do: raise(Web.Status.NotFound)

    socket
    |> assign(page_title: "Team settings · Safety reports")
    |> load()
    |> then(&{:ok, &1})
  end

  defp load(socket) do
    fields = SafetyReportField.get_all(socket.assigns.current_team.id)

    values =
      Map.new(fields, &{Integer.to_string(&1.id), to_string(SafetyReportField.filled_by(&1))})

    assign(socket, fields: fields, values: values, errors: %{})
  end

  def render(assigns) do
    ~H"""
    <.team_settings_tabs team={@current_team} current={:safety_reports} />
    <div class="measure">
      <p class="lead">
        Who answers each of {D4H.service_name(@current_team)}'s report fields. SAR Duty can fill in the name, mobile phone, and email of who wrote the report. It can do the same for the team admin who accepts it.
      </p>
      <p class="mb-6">
        The person reporting answers on Write a safety report. A team admin answers on the report before accepting it. Nobody leaves it out of SAR Duty.
      </p>

      <p :if={@fields == []} id="safety-report-fields-none">
        {D4H.service_name(@current_team)} has no report fields for your team.
      </p>

      <.form
        :if={@fields != []}
        for={%{}}
        as={:filled_by}
        id="safety-report-fields-form"
        phx-change="validate"
        phx-submit="save"
      >
        <.input
          :for={field <- @fields}
          id={"safety-report-field-#{field.id}"}
          name={"filled_by[#{field.id}]"}
          type="select"
          label={field.title}
          options={SafetyReportField.options(field)}
          value={@values[Integer.to_string(field.id)]}
          errors={List.wrap(@errors[field.id])}
        >
          <:label_end>
            <span :if={field.required} class="ml-2"><.badge>Needed to accept</.badge></span>
            <span :if={field.restricted} class="ml-2"><.badge kind={:outline}>
              Team admins only
            </.badge></span>
          </:label_end>
          {field.hint}
        </.input>
        <.form_actions>
          <.button id="safety-report-fields-save" variant={:success} phx-disable-with="Saving…">
            Save fields
          </.button>
        </.form_actions>
      </.form>
    </div>
    """
  end

  def handle_event("validate", params, socket),
    do:
      {:noreply,
       assign(socket, values: Map.merge(socket.assigns.values, params["filled_by"] || %{}))}

  def handle_event("save", params, socket) do
    values = params["filled_by"] || %{}

    case SaveSafetyReportFields.call(socket.assigns.current_team, values) do
      {:ok, _fields} ->
        {:noreply, socket |> put_flash(:info, "Saved who fills in each field.") |> load()}

      {:error, errors} ->
        socket
        |> assign(values: Map.merge(socket.assigns.values, values), errors: errors)
        |> put_flash(:error, "Nothing saved. Fix each field with an error.")
        |> then(&{:noreply, &1})
    end
  end
end
