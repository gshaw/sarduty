defmodule Web.SafetyReportLive do
  use Web,
      {:live_view_app_layout, access: :team, view_events: ["answer"], member_events: ["delete"]}

  import Web.Components.CustomFields, only: [custom_fields_table: 1, custom_field_inputs: 1]
  import Web.Components.OpenInMaps

  alias App.Model.CustomField
  alias App.Model.Member
  alias App.Model.SafetyReport
  alias App.Model.SafetyReportField
  alias App.Model.SafetyReportFile
  alias App.Model.Team
  alias App.Operation.SaveSafetyReport
  alias App.Operation.SendSafetyReport
  alias Service.Format
  alias Web.SafetyReportText

  # One safety report (#841), /teams/:subdomain/safety-reports/:id, on the record layout:
  # its facts beside what happened and its photos. A team admin sees any of the team's,
  # and accepts a waiting one into D4H or declines it with a reason the member sees; a
  # member sees only their own. A report D4H has can be changed, never declined or
  # deleted in SAR Duty (#841 pick 9). A send that didn't finish says so, and Send again
  # sends the steps left. A team admin's own report takes a box that says they meant it
  # (#697): another team admin should accept it.
  def mount(%{"id" => id} = params, _session, socket) do
    team = socket.assigns.current_team
    if !Team.safety_reports?(team), do: raise(Web.Status.NotFound)

    if socket.assigns.team_admin? and SafetyReport.link?(team, id, params["link"]) and
         !SafetyReport.exists?(team, id) do
      socket
      |> put_flash(:info, "That safety report is gone: the member or a team admin deleted it.")
      |> push_navigate(to: ~p"/teams/#{team}/safety-reports")
      |> then(&{:ok, &1})
    else
      socket
      |> assign(own: false)
      |> load(id)
      |> assign_decline_form(%{})
      |> then(&{:ok, &1})
    end
  end

  defp load(socket, id) do
    %{current_team: team, current_member: member, team_admin?: team_admin?} = socket.assigns
    writer = SaveSafetyReport.writer(team, member, team_admin?, socket.assigns.current_user)

    report =
      cond do
        team_admin? -> SafetyReport.find!(team, id)
        member -> SafetyReport.find_for_member!(member, id)
        true -> raise Web.Status.NotFound
      end

    titles = SafetyReport.titles(team)
    title = SafetyReport.title(report, titles, team.timezone)
    steps_left = SafetyReport.steps_left(report)

    socket
    |> assign(
      page_title: title,
      title: title,
      report: report,
      writer: writer,
      own_report?: SafetyReport.own?(report, writer),
      steps_left: steps_left,
      lost_files: SafetyReport.lost_files(report),
      waiting_files: SafetyReport.waiting_files(report),
      paused_files: SafetyReport.paused_files(report),
      category: SafetyReport.category(report, titles),
      severity: SafetyReport.severity(report, titles)
    )
    |> assign_fields()
    |> assign_answers(form_values(report.custom_values || %{}))
  end

  defp decided_by(team, report),
    do: Member.name_for_user(team, report.decided_by_user, DateTime.utc_now())

  defp assign_fields(socket) do
    %{current_team: team, report: report, team_admin?: team_admin?} = socket.assigns
    answering? = team_admin? and report.status == :waiting and socket.assigns.steps_left == []
    fields = SafetyReportField.get_all(team.id)
    asks = if answering?, do: asks(socket.assigns, fields), else: []
    filled = if answering?, do: SafetyReportField.filled_fields(fields) -- asks, else: []

    assign(socket,
      decided_by: decided_by(team, report),
      fields: fields,
      answering?: answering?,
      admin_fields: asks,
      filled_fields: filled,
      reporter_name: report.member == nil && SafetyReportField.reporter_name(report, fields),
      field_rows:
        CustomField.rows(fields -- (asks ++ filled), report.custom_values, team.timezone,
          restricted: team_admin?,
          missing: answering?
        )
    )
  end

  defp asks(%{report: report, current_user: user, writer: writer}, fields),
    do: SendSafetyReport.team_admin_asks(report, fields, user, member: writer)

  defp assign_answers(socket, answers) do
    %{report: report, fields: fields, writer: writer, current_user: user} = socket.assigns

    values =
      SendSafetyReport.accept_values(report, fields, user, answers: answers, member: writer)

    assign(socket,
      answers: answers,
      accept_values: values,
      missing: SafetyReportField.missing(fields, values)
    )
  end

  defp form_values(values) do
    Map.new(values, fn
      {id, list} when is_list(list) -> {id, Enum.map(list, &to_string/1)}
      {id, value} -> {id, value}
    end)
  end

  defp assign_decline_form(socket, params, errors \\ []),
    do: assign(socket, :decline_form, to_form(params, as: "decline", errors: errors))

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Safety reports" path={~p"/teams/#{@current_team}/safety-reports"} />
      <:item label={@title} />
    </.breadcrumbs>
    <h1 class="title">{@title}</h1>

    <.banner
      :if={@steps_left != [] and @team_admin?}
      id="safety-report-steps-left"
      kind={:warning}
      title={"Not all of it reached #{@service}"}
    >
      <%= if @paused_files == [] do %>
        <p>{steps_left_text(@report, @service)}</p>
        <p :if={error = first_error(@steps_left)} class="hint">{error}</p>
        <form id="safety-report-send-again" phx-submit="send-again" class="mt-2">
          <.button id="safety-report-send-again-button" phx-disable-with="Sending…">
            Send again
          </.button>
        </form>
      <% else %>
        <p>
          SAR Duty did not keep {file_names(@paused_files)}, so the report is not approved in {@service} yet. Accept it without the file?
        </p>
        <form id="safety-report-send-without" phx-submit="send-without" class="mt-2">
          <.button id="safety-report-send-without-button" phx-disable-with="Sending…">
            Accept without it
          </.button>
        </form>
      <% end %>
    </.banner>

    <.banner
      :if={@lost_files != [] and @team_admin?}
      id="safety-report-lost-files"
      kind={:warning}
      title={"Some files did not reach #{@service}"}
    >
      <p>SAR Duty did not keep them, so they were not sent: {Enum.join(@lost_files, ", ")}.</p>
    </.banner>

    <div class="content-wrapper">
      <aside class="content-1/3">
        <dl id="safety-report-details">
          <dt>Status</dt>
          <dd id="safety-report-status">
            <SafetyReportText.status_badge report={@report} />
            <span :if={@report.status == :accepted}>Accepted</span>
            <span :if={@report.decided_at} class="hint block">
              {Format.datetime_short(@report.decided_at, @current_team.timezone)}{if @decided_by,
                do: ", #{@decided_by}"}
            </span>
          </dd>
          <div :if={@report.status == :declined}>
            <dt>Reason</dt>
            <dd id="safety-report-decline-reason">{@report.decline_reason}</dd>
          </div>
          <div :if={@reporter_name}>
            <dt>Reporter</dt>
            <dd id="safety-report-reporter">
              {@reporter_name} <span class="hint block">Written in {@service}</span>
            </dd>
          </div>
          <div :if={@report.member}>
            <dt>Member</dt>
            <dd id="safety-report-member">
              <.a navigate={~p"/teams/#{@current_team}/members/#{@report.member_id}"}>{@report.member.name}</.a>
            </dd>
          </div>
          <div :if={@report.starts_at}>
            <dt>When</dt>
            <dd id="safety-report-when">
              {Format.datetime_medium(@report.starts_at, @current_team.timezone)}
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
          <div :if={@report.member}>
            <dt>Sent</dt>
            <dd id="safety-report-sent">
              {Format.datetime_medium(@report.inserted_at, @current_team.timezone)}
            </dd>
          </div>
        </dl>

        <section :if={actions?(assigns)} id="safety-report-actions" class="mt-8">
          <h2 class="subheading">Actions</h2>
          <p :if={can_change?(assigns)} class="action">
            <.a
              id="safety-report-change"
              navigate={~p"/teams/#{@current_team}/safety-reports/#{@report.id}/edit"}
            >Change report</.a>
          </p>
          <p :if={can_delete?(assigns)} class="action">
            <.a
              id="safety-report-delete"
              href="#"
              phx-click="delete"
              phx-disable-with="Deleting…"
              data-confirm="Delete this safety report? It cannot be undone."
            >Delete report</.a>
          </p>
        </section>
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

        <section
          :if={@report.documents != [] or @waiting_files != []}
          id="safety-report-photos"
          class="mb-8"
        >
          <h2 class="heading">Photos and PDFs</h2>
          <ul class="grid grid-cols-2 md:grid-cols-3 gap-4 mb-2">
            <li
              :for={document <- @report.documents}
              id={"safety-report-document-#{document["d4h_document_id"]}"}
            >
              <%= if SafetyReport.photo_document?(document) do %>
                <a href={document_path(@current_team, @report, document)} target="_blank">
                  <img src={document_path(@current_team, @report, document)} alt={document["title"]} />
                </a>
                <span class="hint block">{document["title"]}</span>
              <% else %>
                <.a
                  href={document_path(@current_team, @report, document)}
                  target="_blank"
                >{document["title"]}</.a>
              <% end %>
            </li>
            <li :for={file <- @waiting_files} id={"safety-report-photo-#{file.id}"}>
              <%= if SafetyReportFile.photo?(file) do %>
                <a href={file_path(@current_team, @report, file)} target="_blank">
                  <img src={file_path(@current_team, @report, file)} alt={file.file_name} />
                </a>
                <span class="hint block">{file.file_name}</span>
              <% else %>
                <.a href={file_path(@current_team, @report, file)} target="_blank">{file.file_name}</.a>
              <% end %>
            </li>
          </ul>
          <p :if={@waiting_files != []} class="hint">
            Kept until a team admin decides. Accepting sends them with the report.
          </p>
        </section>

        <section :if={@field_rows != []} id="safety-report-fields" class="mb-8">
          <h2 class="heading">Fields</h2>
          <.custom_fields_table id="safety-report-field-values" rows={@field_rows} />
        </section>

        <section :if={@answering?} id="safety-report-accept" class="mb-8">
          <h2 class="heading">Accept</h2>
          <p class="hint">
            {accept_hint(@report, @service)}
          </p>
          <.form for={%{}} id="accept-form" phx-change="answer" phx-submit="accept" class="measure">
            <p :if={@missing != []} id="safety-report-missing" class="field-missing mb-6">
              <span class="label block mb-1">{missing_text(@missing, @fields)}</span>
              <span class="hint">Accept report waits until they're answered.</span>
            </p>
            <div :if={@admin_fields != []} id="safety-report-questions">
              <.custom_field_inputs
                fields={@admin_fields}
                values={@answers}
                needed="Needed to accept"
                flag_missing?={true}
                bundle_tag="h3"
                timezone={@current_team.timezone}
              />
            </div>
            <section :if={@filled_fields != []} id="safety-report-filled" class="mb-6">
              <h3 class="subheading">Filled in by SAR Duty</h3>
              <dl>
                <div
                  :for={field <- @filled_fields}
                  id={"safety-report-filled-#{field.d4h_custom_field_id}"}
                >
                  <dt>{field.title}</dt>
                  <dd>
                    <% value = @accept_values[Integer.to_string(field.d4h_custom_field_id)] %>
                    <span :if={value}>{CustomField.display(field, value, @current_team.timezone)}</span>
                    <.badge :if={!value and field.required} kind={:warning}>Missing</.badge>
                    <span :if={!value and !field.required} class="hint">None</span>
                    <span class="hint block">{SafetyReportField.label(field.filled_by)}</span>
                  </dd>
                </div>
              </dl>
            </section>
            <SafetyReportText.own_box :if={@own_report?} checked={@own} />
            <.form_actions>
              <.button
                id="safety-report-accept-button"
                name="do"
                value="accept"
                variant={:success}
                disabled={(@own_report? and !@own) or @missing != []}
                phx-disable-with="Sending…"
              >
                Accept report
              </.button>
              <.button
                :if={@admin_fields != []}
                id="safety-report-save-answers"
                name="do"
                value="save"
                phx-disable-with="Saving…"
              >
                Save answers
              </.button>
            </.form_actions>
          </.form>
        </section>

        <section
          :if={@team_admin? and SafetyReport.can_decline?(@report)}
          id="safety-report-decline"
          class="mb-8"
        >
          <h2 class="heading">Decline</h2>
          <.form for={@decline_form} id="decline-form" phx-submit="decline" class="measure">
            <.input field={@decline_form[:reason]} type="textarea" rows="3" label="Reason">
              {who(@report)} sees this on Safety reports. A declined report is not sent.
            </.input>
            <.form_actions>
              <.button
                id="safety-report-decline-button"
                variant={:danger}
                phx-disable-with="Declining…"
              >
                Decline report
              </.button>
            </.form_actions>
          </.form>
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

  defp file_path(team, report, file),
    do: ~p"/teams/#{team}/safety-reports/#{report.id}/files/#{file.id}"

  defp document_path(team, report, document),
    do: ~p"/teams/#{team}/safety-reports/#{report.id}/documents/#{document["d4h_document_id"]}"

  defp who(%SafetyReport{member: %Member{} = member}), do: Member.first_name(member)
  defp who(_report), do: "The member"

  defp accept_hint(report, service) do
    if SafetyReport.in_d4h?(report),
      do: "Accepting approves the report in #{service}.",
      else: "Accepting sends the report to #{service} with its photos, and approves it."
  end

  defp steps_left_text(%SafetyReport{status: :accepted}, service),
    do:
      "The change didn't finish, so the report may not be approved in #{service}. Send again to finish it."

  defp steps_left_text(_report, service),
    do: "The report isn't approved in #{service} yet. Send again to send the steps left."

  defp missing_text(missing, fields) do
    required = Enum.count(fields, & &1.required)

    missing
    |> length()
    |> Service.Format.count(
      one: "%d of #{required} answers needed to accept is empty.",
      many: "%d of #{required} answers needed to accept are empty."
    )
  end

  defp first_error(rows), do: Enum.find_value(rows, & &1.error)

  defp file_names(rows), do: Enum.map_join(rows, ", ", & &1.new_value["file_name"])

  # A team admin changes any but a declined report; a member their own while it waits.
  defp can_change?(%{team_admin?: true, report: report}), do: report.status != :declined
  defp can_change?(%{report: report}), do: SafetyReport.member_can_change?(report)

  # Never one D4H has (#841 pick 9).
  defp can_delete?(%{team_admin?: true, report: report, own_report?: false}),
    do: SafetyReport.can_decline?(report)

  defp can_delete?(%{report: report}), do: SafetyReport.member_can_delete?(report)

  defp actions?(assigns), do: can_change?(assigns) or can_delete?(assigns)

  def handle_event("answer", params, socket) do
    socket
    |> assign(:own, params["own"] == "true")
    |> assign_answers(Map.merge(socket.assigns.answers, params["fields"] || %{}))
    |> then(&{:noreply, &1})
  end

  def handle_event("accept", %{"do" => "save"} = params, socket) do
    %{current_team: team, current_user: user, report: report} = socket.assigns
    answers = params["fields"] || %{}
    opts = [member: socket.assigns.writer]
    result = SendSafetyReport.save_answers(team, report, answers, user, DateTime.utc_now(), opts)
    {:noreply, after_send(socket, result, "Answers saved.")}
  end

  def handle_event("accept", params, socket) do
    %{current_team: team, current_user: user, writer: writer, report: report} = socket.assigns
    opts = [member: writer, own: params["own"] == "true", answers: params["fields"] || %{}]
    result = SendSafetyReport.accept(team, report, user, DateTime.utc_now(), opts)
    {:noreply, after_accept(socket, result)}
  end

  def handle_event("send-again", _params, socket) do
    %{current_team: team, current_user: user, report: report} = socket.assigns
    result = SendSafetyReport.send_again(team, report, user, DateTime.utc_now())
    {:noreply, after_send(socket, result, "Safety report sent.")}
  end

  def handle_event("send-without", _params, socket) do
    %{current_team: team, current_user: user, report: report, paused_files: paused} =
      socket.assigns

    without = Enum.map(paused, & &1.new_value["file_id"])
    result = SendSafetyReport.send_again(team, report, user, DateTime.utc_now(), without: without)
    {:noreply, after_accept(socket, result)}
  end

  def handle_event("decline", %{"decline" => %{"reason" => reason}}, socket) do
    %{current_team: team, current_user: user, report: report} = socket.assigns

    case SaveSafetyReport.decline(team, report, reason, user, DateTime.utc_now()) do
      {:ok, _declined} ->
        socket
        |> put_flash(:info, "Safety report declined.")
        |> push_navigate(to: Web.SafetyReportCollectionLive.view_path(team, :waiting))
        |> then(&{:noreply, &1})

      {:error, :decided} ->
        {:noreply, decided(socket)}

      {:error, changeset} ->
        errors = for {:decline_reason, error} <- changeset.errors, do: {:reason, error}
        {:noreply, assign_decline_form(socket, %{"reason" => reason}, errors)}
    end
  end

  def handle_event("delete", _params, socket) do
    %{current_team: team, writer: writer, team_admin?: team_admin?, report: report} =
      socket.assigns

    result =
      if team_admin? and !SafetyReport.own?(report, writer),
        do: SaveSafetyReport.delete(team, report),
        else: SaveSafetyReport.delete_own(writer, report)

    case result do
      :ok ->
        socket
        |> put_flash(:info, "Safety report deleted.")
        |> push_navigate(to: ~p"/teams/#{team}/safety-reports")
        |> then(&{:noreply, &1})

      {:error, :decided} ->
        {:noreply, decided(socket)}
    end
  end

  # Accept, like Decline, goes back to Waiting, so a team admin works through the queue.
  defp after_accept(socket, {:ok, _report}) do
    socket
    |> put_flash(:info, "Safety report accepted.")
    |> push_navigate(
      to: Web.SafetyReportCollectionLive.view_path(socket.assigns.current_team, :waiting)
    )
  end

  defp after_accept(socket, result), do: after_send(socket, result, nil)

  defp after_send(socket, {:ok, _report}, text) do
    socket
    |> put_flash(:info, text)
    |> load(socket.assigns.report.id)
  end

  defp after_send(socket, {:error, :decided}, _text), do: decided(socket)

  defp after_send(socket, {:error, :own}, _text),
    do: put_flash(socket, :error, SafetyReportText.own_refused())

  defp after_send(socket, {:error, text}, _text) do
    socket
    |> put_flash(:error, text)
    |> load(socket.assigns.report.id)
  end

  defp decided(socket) do
    socket
    |> put_flash(:error, "Another team admin has decided this report.")
    |> load(socket.assigns.report.id)
  end
end
