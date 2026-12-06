defmodule Web.SafetyReportFormLive do
  use Web,
      {:live_view_app_layout,
       access: :team,
       view_events: ["validate", "cancel-upload", "remove-file"],
       member_events: ["save"]}

  import Web.Components.CustomFields, only: [custom_field_inputs: 1]
  import Web.Components.FileDrop

  alias App.Model.Activity
  alias App.Model.SafetyReport
  alias App.Model.SafetyReportField
  alias App.Model.SafetyReportFile
  alias App.Model.Team
  alias App.Operation.SaveSafetyReport
  alias App.Operation.SendSafetyReport
  alias Service.Format
  alias Web.Components.PlaceBox

  # Write a safety report (#841), /teams/:subdomain/safety-reports/new, with
  # `?activity=<id>` to start on one, and Change report, /safety-reports/:id/edit. Anyone
  # who is a member writes one. A member changes their own while it waits; a team admin
  # changes any but a declined one. A report D4H has changes there at once
  # (App.Operation.SendSafetyReport), with no photos: they went with it.
  def mount(params, _session, socket) do
    %{current_team: team, team_admin?: team_admin?} = socket.assigns
    if !Team.safety_reports?(team), do: raise(Web.Status.NotFound)
    writer = writer(socket.assigns)
    report = params["id"] && find!(team, writer, team_admin?, params["id"])
    if !report and !writer, do: raise(Web.Status.NotFound)

    choices = choices(socket.assigns, report, params["activity"])

    socket
    |> assign(writer: writer)
    |> assign_report(report, choices, params["activity"])
    |> allow_files()
    |> assign_form(start_params(report, params["activity"], choices, team), nil)
    |> then(&{:ok, &1})
  end

  defp allow_files(socket) do
    allow_upload(socket, :files,
      accept: ~w(image/* application/pdf),
      max_entries: SafetyReportFile.max(),
      max_file_size: Service.MemberFile.max_bytes()
    )
  end

  defp choices(%{current_team: team, team_admin?: team_admin?}, report, activity_id) do
    SaveSafetyReport.choices(team, report,
      team_admin?: team_admin? and report != nil,
      activity_id: activity_id
    )
  end

  defp writer(%{current_team: team, current_member: member, team_admin?: admin?} = assigns),
    do: SaveSafetyReport.writer(team, member, admin?, assigns.current_user)

  defp assign_report(socket, report, choices, activity_id) do
    assign(socket,
      report: report,
      from_activity: !report && activity(choices, activity_id),
      choices: choices,
      removed: MapSet.new(),
      filled:
        socket.assigns.current_team.id
        |> SafetyReportField.get_all()
        |> SafetyReportField.filled_fields(),
      page_title: if(report, do: "Change report", else: "Write a safety report"),
      photos?: !report or !SafetyReport.in_d4h?(report)
    )
  end

  defp find!(team, _member, true = _team_admin?, id) do
    report = SafetyReport.find!(team, id)
    if report.status == :declined, do: raise(Web.Status.NotFound)
    report
  end

  defp find!(_team, member, false, id) do
    report = SafetyReport.find_for_member!(member, id)
    if !SafetyReport.member_can_change?(report), do: raise(Web.Status.NotFound)
    report
  end

  defp activity(choices, id), do: Enum.find(choices.activities, &(to_string(&1.id) == id))

  defp start_params(nil, activity_id, choices, team) do
    case activity(choices, activity_id) do
      %Activity{} = activity ->
        %{
          "activity_id" => to_string(activity.id),
          "starts_at_local" => started_local(activity, team.timezone),
          "address" => activity.address,
          "coordinate" => activity.coordinate
        }

      nil ->
        %{}
    end
  end

  defp start_params(report, _activity_id, _choices, team) do
    %{
      "activity_id" => report.activity_id && to_string(report.activity_id),
      "starts_at_local" => report |> SafetyReport.starts_at_local(team.timezone) |> input_time(),
      "address" => report.address,
      "coordinate" => report.coordinate,
      "d4h_category_id" => report.d4h_category_id && to_string(report.d4h_category_id),
      "d4h_severity_id" => report.d4h_severity_id && to_string(report.d4h_severity_id),
      "description" => report.description,
      "cause" => report.cause,
      "measures" => report.measures,
      "fields" => form_values(report.custom_values || %{})
    }
  end

  defp form_values(values) do
    Map.new(values, fn
      {id, list} when is_list(list) -> {id, Enum.map(list, &to_string/1)}
      {id, value} -> {id, value}
    end)
  end

  # A coming activity's start isn't when anything happened, so When starts empty.
  defp started_local(activity, timezone) do
    if Activity.started?(activity, DateTime.utc_now()),
      do: local(activity.started_at, timezone)
  end

  defp local(at, timezone),
    do: %SafetyReport{starts_at: at} |> SafetyReport.starts_at_local(timezone) |> input_time()

  defp input_time(nil), do: nil
  defp input_time(naive), do: naive |> NaiveDateTime.to_iso8601() |> String.slice(0, 16)

  defp assign_form(socket, params, action) do
    changeset =
      (socket.assigns.report || %SafetyReport{})
      |> SafetyReport.changeset(params, socket.assigns.choices)
      |> Map.put(:action, action)

    assign(socket,
      params: params,
      answers: params["fields"] || %{},
      form: to_form(changeset, as: "report")
    )
  end

  defp parent(%{report: nil, from_activity: %Activity{} = activity, current_team: team}),
    do: ~p"/teams/#{team}/activities/#{activity.id}"

  defp parent(%{report: nil, current_team: team}),
    do: ~p"/teams/#{team}/safety-reports?view=yours"

  defp parent(%{report: report, current_team: team}),
    do: ~p"/teams/#{team}/safety-reports/#{report.id}"

  defp activity_options(activities, timezone) do
    for activity <- activities do
      {"#{activity.title} · #{Format.date_short(activity.started_at, timezone)}", activity.id}
    end
  end

  def render(assigns) do
    assigns = assign(assigns, parent: parent(assigns))

    ~H"""
    <.breadcrumbs :if={@from_activity}>
      <:item label="Activities" path={~p"/teams/#{@current_team}/activities"} />
      <:item label={@from_activity.ref_id || @from_activity.title} path={@parent} />
      <:item label={@page_title} />
    </.breadcrumbs>
    <.breadcrumbs :if={!@from_activity}>
      <:item label="Safety reports" path={~p"/teams/#{@current_team}/safety-reports"} />
      <:item label={@page_title} />
    </.breadcrumbs>
    <h1 class="title">{@page_title}</h1>
    <p :if={!@report} class="lead measure">
      Tell team admins when someone is hurt or ill, something is lost or damaged, or something nearly goes wrong. Only you and team admins see your reports.
    </p>
    <p :if={@report && SafetyReport.in_d4h?(@report)} class="lead measure">
      Saving changes the report in {@service} at once.
    </p>

    <.form
      for={@form}
      id="safety-report-form"
      class="measure"
      phx-change="validate"
      phx-submit="save"
    >
      <.error_summary form={@form} />
      <.input
        field={@form[:activity_id]}
        type="combobox"
        label="Activity (optional)"
        prompt="Select an activity"
        options={activity_options(@choices.activities, @current_team.timezone)}
      >
        Leave it empty if it did not happen on an activity.
      </.input>
      <.input field={@form[:starts_at_local]} type="datetime-local" label="When" />
      <.live_component
        module={PlaceBox}
        id="safety-report-place"
        team={@current_team}
        field={@form[:address]}
        coordinate={@form[:coordinate]}
        label="Where (optional)"
        kind={:incident}
      />
      <.input
        field={@form[:d4h_category_id]}
        type="select"
        label="Category"
        prompt="Select a category"
        options={@choices.categories}
      />
      <.input
        field={@form[:d4h_severity_id]}
        type="select"
        label="Severity"
        prompt="Select a severity"
        options={@choices.severities}
      />
      <.input field={@form[:description]} type="textarea" rows="4" label="What happened">
        What you saw, in the order it happened.
      </.input>
      <.input field={@form[:cause]} type="textarea" rows="3" label="Cause (optional)">
        What led to it.
      </.input>
      <.input field={@form[:measures]} type="textarea" rows="3" label="What was done (optional)">
        First aid, a change of plan, an item taken out of use.
      </.input>

      <section
        :if={@choices.fields != [] or loose_errors(@form) != []}
        id="safety-report-questions"
        class="mt-8"
      >
        <div :if={loose_errors(@form) != []} id={@form[:custom_values].id}>
          <.error :for={error <- loose_errors(@form)}>{translate_error(error)}</.error>
        </div>
        <.custom_field_inputs
          fields={@choices.fields}
          values={@answers}
          errors={field_errors(@form)}
          needed="Needed to accept"
          flag_missing?={@report != nil and @report.status == :accepted}
          timezone={@current_team.timezone}
        />
      </section>

      <%!-- The field's id, so the error summary's link lands on the files. --%>
      <.file_drop
        :if={@photos?}
        id={@form[:files].id}
        upload={@uploads.files}
        label="Photos (optional)"
        kinds="photos or PDFs"
        errors={Enum.map(@form[:files].errors, &translate_error/1)}
      >
        Photos or PDFs, up to {SafetyReportFile.max()}, {Format.file_size(
          Service.MemberFile.max_bytes()
        )} each.
        <:current :if={@report && kept(@report, @removed) != []}>
          <ul id="safety-report-kept-files" class="mb-0">
            <li :for={file <- kept(@report, @removed)} id={"safety-report-file-#{file.id}"}>
              {file.file_name}, <span class="hint">{Format.file_size(file.file_size)}</span>
              <.a href="#" phx-click="remove-file" phx-value-id={file.id}>Remove</.a>
            </li>
          </ul>
        </:current>
      </.file_drop>

      <p :if={!@report and yours(@filled) != []} id="safety-report-filled" class="hint measure">
        SAR Duty adds your {Format.and_list(yours(@filled))} from your member details.
      </p>

      <.form_actions>
        <.button
          id="safety-report-save"
          variant={:success}
          phx-disable-with={if @report, do: "Saving…", else: "Sending…"}
          disabled={@viewing_as != nil}
        >
          {if @report, do: "Save report", else: "Send report"}
        </.button>
        <.button id="safety-report-cancel" navigate={@parent}>Cancel</.button>
      </.form_actions>
    </.form>
    """
  end

  defp yours(filled) do
    words = %{reporter_name: "name", reporter_phone: "mobile phone", reporter_email: "email"}

    for key <- [:reporter_name, :reporter_phone, :reporter_email],
        Enum.any?(filled, &(&1.filled_by == key)),
        do: words[key]
  end

  defp loose_errors(form), do: Enum.reject(form[:custom_values].errors, &field_error?/1)

  defp field_errors(form) do
    form[:custom_values].errors
    |> Enum.filter(&field_error?/1)
    |> Enum.group_by(
      fn {_message, opts} -> String.replace_prefix(opts[:input_id], "custom-field-", "") end,
      &translate_error/1
    )
  end

  defp field_error?({_message, opts}), do: Keyword.has_key?(opts, :input_id)

  defp kept(report, removed), do: Enum.reject(report.files, &MapSet.member?(removed, &1.id))

  def handle_event("validate", %{"report" => params} = event, socket) do
    params = with_answers(params, event)

    if event["_target"] == ["report", "address"],
      do: PlaceBox.typed("safety-report-place", params["address"])

    params =
      if event["_target"] == ["report", "activity_id"] and !socket.assigns.report,
        do: from_activity(params, socket.assigns),
        else: params

    {:noreply, assign_form(socket, params, :validate)}
  end

  def handle_event("validate", _params, socket), do: {:noreply, socket}

  def handle_event("cancel-upload", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :files, ref)}

  def handle_event("remove-file", %{"id" => id}, socket) do
    case Integer.parse(id) do
      {id, ""} -> {:noreply, update(socket, :removed, &MapSet.put(&1, id))}
      _other -> {:noreply, socket}
    end
  end

  def handle_event("save", %{"report" => params} = event, socket) do
    params = with_answers(params, event)

    socket = assign_form(socket, params, :insert)
    changeset = socket.assigns.form.source

    if changeset.valid?,
      do: save(socket, params),
      else: {:noreply, socket}
  end

  defp with_answers(params, event), do: Map.put(params, "fields", event["fields"] || %{})

  defp from_activity(params, %{choices: choices, current_team: team}) do
    case activity(choices, params["activity_id"]) do
      %Activity{} = activity ->
        params
        |> fill_empty("starts_at_local", started_local(activity, team.timezone))
        |> fill_place(activity)

      nil ->
        params
    end
  end

  defp fill_empty(params, key, value) do
    if params[key] in [nil, ""], do: Map.put(params, key, value), else: params
  end

  defp fill_place(params, activity) do
    if params["address"] in [nil, ""] and params["coordinate"] in [nil, ""],
      do:
        Map.merge(params, %{"address" => activity.address, "coordinate" => activity.coordinate}),
      else: params
  end

  def handle_info({PlaceBox, values}, socket) do
    params =
      Map.merge(socket.assigns.params, %{
        "address" => values["place"],
        "coordinate" => values["coordinate"]
      })

    {:noreply, assign_form(socket, params, :validate)}
  end

  defp save(socket, params) do
    %{report: report, current_team: team} = socket.assigns
    files = if socket.assigns.photos?, do: consume_files(socket), else: []
    {:noreply, socket |> result(params, files) |> after_save(report, team)}
  end

  defp result(socket, params, files) do
    %{
      report: report,
      choices: choices,
      current_team: team,
      writer: member,
      current_user: user,
      removed: removed
    } = socket.assigns

    removed = MapSet.to_list(removed)

    cond do
      !report ->
        {socket, SaveSafetyReport.write(member, params, files, choices)}

      SafetyReport.in_d4h?(report) ->
        {socket, SendSafetyReport.change(team, report, params, user, DateTime.utc_now(), choices)}

      socket.assigns.team_admin? ->
        {socket, SaveSafetyReport.change(team, report, params, files, removed, choices)}

      true ->
        {socket, SaveSafetyReport.change_own(member, report, params, files, removed, choices)}
    end
  end

  defp consume_files(socket) do
    consume_uploaded_entries(socket, :files, fn %{path: path}, entry ->
      {:ok, %{bytes: File.read!(path), file_name: entry.client_name}}
    end)
  end

  defp after_save({socket, {:ok, _saved}}, nil, team) do
    socket
    |> put_flash(:info, "Safety report sent. A team admin looks at it next.")
    |> push_navigate(to: ~p"/teams/#{team}/safety-reports?view=yours")
  end

  defp after_save({socket, {:ok, saved}}, _report, team) do
    socket
    |> put_flash(:info, "Safety report saved.")
    |> push_navigate(to: ~p"/teams/#{team}/safety-reports/#{saved.id}")
  end

  defp after_save({socket, {:error, :decided}}, _report, team) do
    socket
    |> put_flash(
      :error,
      "This report cannot change. A team admin has decided it since you opened it."
    )
    |> push_navigate(to: ~p"/teams/#{team}/safety-reports")
  end

  defp after_save({socket, {:error, %Ecto.Changeset{} = changeset}}, _report, _team),
    do: assign(socket, form: to_form(changeset, as: "report"))

  defp after_save({socket, {:error, text}}, report, team) do
    socket
    |> put_flash(:error, text)
    |> push_navigate(to: ~p"/teams/#{team}/safety-reports/#{report.id}")
  end
end
