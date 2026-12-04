defmodule Web.ReportFormLive do
  @moduledoc """
  New report and Change report (#768). Save report in the bar at the window's foot; the name and description
  first, then the query and its rows as you type (#784). The preview draws the page's clauses too
  (#784): its tiles, filters, and headers pick as they will on the report's page. Save
  keeps the query and the picked values, never the rows. Under the query, the fields of
  the subject after `from` as buttons; a click puts one in the query where the cursor is.
  How to write a report has the page's clauses and what each chart takes. `?from=<id>` starts from a copy of another report, such as a
  built-in one. `?list=<slug>` is Save as report on a list such as Activities (#784): the
  list's text, with the list's picks as the values and in the name.

  AI writing (docs/ai-writing.md): when it's open to the admin, a column beside the
  report, above it under 1024px: the asks as a conversation, oldest first, in the page
  only, each with AI's note and Undo when it changed the report; then the describe box.
  The query is hidden, since AI writes it; Show query opens it. Each ask runs in
  `start_async` (App.Operation.AskAI) with the visit's earlier asks and notes, and fills
  the form as typing would, so the rows rerun here, on the team's records, after Claude
  is done. The running ask shows at once, with Thinking… and Stop under it. Undo puts back
  the query, name, and description from before an ask and drops the asks after it. A
  failed or stopped ask is a toast, and its words go back in the box. Nothing is saved
  until Save, which notes the version came from AI. With AI writing open, What changed
  goes: AI writes the History line after the save (App.Operation.WriteHistoryLine).

  A blank New report with AI writing open starts with the box alone, then built-in
  reports to start from (BuiltIn.starters/1) and Write the query yourself. The first
  ask that changes the report, or Write the query yourself, opens the editor.

  The name is the page's title and the description the line under it (#834). Rename is a
  step of its own: their fields with Rename and Cancel, and the rest of the page hidden
  until one is chosen. A save they stop shows their fields too, with the rest. The fields
  show whenever the query does.

  Changing a saved report asks What changed, kept in its History (#834), unless AI writes
  it. `?version=<id>` is Restore from History: that version's name, description, and
  query, saved as a new version once Save report is pressed, which a toast says.

  Saved AI turns (#1089): after every ask and every change by hand, the name,
  description, query, picks, and the conversation are kept as the person's draft
  (App.Operation.SaveDraft); a new report's once AI has answered. Change report, and a
  blank New report, open again as they were left, with a toast. Save report and Start
  over discard it; Close asks: Discard changes, or Keep for later. Restore from History and a copy open
  as they always did. When someone saved the report after the page or its draft started,
  the toast and the first Save report say so, and the next Save report replaces their
  version.
  """
  use Web, :live_view_app_layout

  import Web.Components.AIWriting
  import Web.Components.PageActions
  import Web.Components.Unsaved
  import Web.Components.ReportPage
  import Web.Components.ReportTable

  alias App.AI.ReportJob
  alias App.Model.ReportVersion
  alias App.Model.SavedReport
  alias App.Operation.AskAI
  alias App.Operation.SaveDraft
  alias App.Operation.SaveReport
  alias App.Operation.WriteHistoryLine
  alias App.Report
  alias App.Report.BuiltIn
  alias App.Report.Catalog
  alias App.Report.Context
  alias App.Report.Error
  alias App.Report.Expr
  alias App.Report.Lists
  alias App.Report.Parser
  alias App.Report.View
  alias App.ViewData.ReportRecords
  alias App.ViewData.Reports
  alias Service.Format
  alias Web.Components.ReportPage

  @preview_rows 50
  @chart_icons %{columns: "chart-column", bars: "chart-bar"}

  @first_query """
  select name, standing, last_attended
  from members
  where counted = true
  order by name
  """

  def mount(params, _session, socket) do
    team = socket.assigns.current_team
    now = DateTime.utc_now()
    {saved, start} = start(socket.assigns.live_action, params, team, now)

    socket
    |> assign(
      page_title: if(saved, do: "Change report", else: "New report"),
      saved: saved,
      base: base(saved),
      now: now,
      context: Context.new(team, now),
      subject: Catalog.subject("members"),
      params: start,
      renaming: false,
      rename_from: nil
    )
    |> assign_opened(SavedReport.changeset(saved || %SavedReport{}, start))
    |> assign_ai(blank_new?(socket.assigns.live_action, params))
    |> open_draft(drafted?(socket.assigns.live_action, params))
    |> preview_params()
    |> restored_toast(params)
    |> then(&{:ok, &1})
  end

  defp preview_params(socket), do: preview(socket, socket.assigns.params)

  # Change report and a blank New report open the person's draft; Restore from History
  # and a copy don't.
  defp drafted?(:edit, params), do: not Map.has_key?(params, "version")
  defp drafted?(:new, params), do: blank_new?(:new, params)

  defp open_draft(socket, false), do: assign(socket, draft_at: nil, rev: 0)

  defp open_draft(socket, true) do
    %{current_user: user, current_team: team, saved: saved} = socket.assigns

    case SaveDraft.open(user, {team, saved}) do
      nil -> assign(socket, draft_at: nil, rev: 0)
      draft -> reopen(socket, draft)
    end
  end

  defp reopen(socket, %{fields: fields, asks: asks, at: at}) do
    %{current_team: team, saved: saved} = socket.assigns
    # A draft from before drafts kept their base is taken as from the report as saved.
    {base, fields} = Map.pop(fields, "base", socket.assigns.base)
    params = Map.merge(socket.assigns.params, fields)

    socket
    |> assign(params: params, ai_asks: asks, starting: false, draft_at: at, rev: 0)
    |> assign(base: base)
    |> assign_form(SavedReport.changeset(saved || %SavedReport{}, params))
    |> put_flash(:info, back_toast(saved, base, at, team))
  end

  defp back_toast(nil, _base, at, team),
    do: "Your new report from #{when_kept(at, team)} is back. Save report to keep it."

  # A draft started before someone saved the report says so: Save report would replace it.
  defp back_toast(saved, base, at, team) do
    if base == base(saved),
      do: "Your changes from #{when_kept(at, team)} are back. Save report to keep them.",
      else:
        "Your changes from #{when_kept(at, team)} are back, but #{saved_by(team, saved)} " <>
          "saved #{saved.name} after you started. Save report replaces their version, and " <>
          "Start over keeps it."
  end

  defp when_kept(at, team), do: Format.day_at_time(at, DateTime.utc_now(), team.timezone)

  # Which save a report is at: its latest version's id, or nil for a new report.
  defp base(nil), do: nil

  defp base(saved) do
    case ReportVersion.latest(saved) do
      nil -> nil
      version -> version.id
    end
  end

  defp saved_by(team, saved),
    do: Reports.last_saved(team, saved, DateTime.utc_now()).by || "a team admin"

  # Keeps the page as the person's draft, after an ask or a change by hand.
  defp keep_draft(socket) do
    %{current_user: user, current_team: team, saved: saved, form: form, ai_asks: asks} =
      socket.assigns

    fields =
      form
      |> fields_params()
      |> Map.put("values", form[:values].value || %{})
      |> Map.put("base", socket.assigns.base)

    rev = socket.assigns.rev + 1
    subject = {team, saved}

    # Nothing to keep discards only this page's own draft: a copy never opened the one
    # waiting from another visit, so it stays.
    if socket.assigns.draft_at == nil and not SaveDraft.keep?(subject, fields, asks),
      do: assign(socket, rev: rev),
      else: save_draft(socket, user, subject, fields, asks, rev)
  end

  defp save_draft(socket, user, subject, fields, asks, rev) do
    case SaveDraft.call(user, subject, fields, asks) do
      {:ok, draft} ->
        assign(socket, draft_at: draft && draft.updated_at, rev: rev)

      {:error, _reason} ->
        socket
        |> assign(draft_at: nil, rev: rev)
        |> put_flash(
          :error,
          "Save report before you leave. SAR Duty could not keep your changes."
        )
    end
  end

  # With AI writing open, the query starts folded: AI writes it. A blank New report
  # starts from the box alone.
  defp assign_ai(socket, blank_new?) do
    %{current_team: team, current_user: user, saved: saved, now: now} = socket.assigns
    ai = AskAI.check(team, user, now)

    assign(socket,
      ai: ai,
      ai_line: WriteHistoryLine.writes?(team, user, saved, nil, now),
      ai_form: ask_form(""),
      ai_pending: nil,
      ai_asks: [],
      starting: blank_new? and ai == :ok,
      query_open: ai != :ok
    )
  end

  defp blank_new?(:new, params), do: not Enum.any?(~w(from list), &Map.has_key?(params, &1))
  defp blank_new?(_action, _params), do: false

  defp start(:edit, %{"id" => id} = params, team, now) do
    case Reports.find(team, id, now) do
      %{saved: %SavedReport{} = saved} -> {saved, edit_start(saved, params)}
      _built_in_or_none -> raise Web.Status.NotFound
    end
  end

  defp start(:new, %{"from" => id}, team, now) do
    report = Reports.find(team, id, now) || raise Web.Status.NotFound

    {nil,
     %{
       "name" => "#{report.name} (copy)",
       "about" => report.about,
       "query" => report.query,
       "values" => report.values
     }}
  end

  defp start(:new, %{"list" => slug} = params, team, now) do
    list = Lists.get(slug) || raise Web.Status.NotFound
    values = Map.drop(params, ["list", "subdomain", "page"])

    {nil,
     %{"name" => list_name(list, values, team, now), "query" => list.query, "values" => values}}
  end

  defp start(:new, _params, _team, _now), do: {nil, %{"query" => @first_query}}

  # Restore from History: what it changes over the saved report.
  defp edit_start(saved, %{"version" => version_id}) do
    with {id, ""} <- Integer.parse(version_id),
         %ReportVersion{} = version <- ReportVersion.get(saved, id) do
      %{"name" => version.name, "about" => version.about, "query" => version.query}
    else
      _not_found -> raise Web.Status.NotFound
    end
  end

  defp edit_start(_saved, _params), do: %{}

  # Restore only fills the page, so a toast says Save report keeps it.
  defp restored_toast(%{assigns: %{saved: saved}} = socket, %{"version" => id}) do
    version = ReportVersion.get(saved, String.to_integer(id))
    at = Format.datetime_short(version.inserted_at, socket.assigns.current_team.timezone)
    put_flash(socket, :info, "Restored the version from #{at}. Save report to keep it.")
  end

  defp restored_toast(socket, _params), do: socket

  # Named for the picks: "Activities: Exercises, 2026, rope".
  defp list_name(list, values, team, now) do
    picks =
      case Report.page(list.query, team, values, now) do
        {:ok, view} -> pick_labels(view)
        {:error, _error} -> []
      end

    name = if picks == [], do: list.name, else: "#{list.name}: #{Enum.join(picks, ", ")}"
    String.slice(name, 0, SavedReport.max_name())
  end

  defp pick_labels(view) do
    tile =
      for %{picked: picked, options: options} = switch <- List.wrap(view.switch),
          picked not in ["all", switch.default],
          {label, ^picked} <- options,
          do: label

    filters =
      for %{picked: picked} = filter <- view.filters,
          picked not in [nil, "all", filter.default],
          {label, ^picked} <- filter.options,
          do: label

    search = if view.q == "", do: [], else: [view.q]
    tile ++ filters ++ search
  end

  defp assign_form(socket, changeset), do: assign(socket, form: to_form(changeset, as: "report"))

  # Runs the query as it stands, for the rows under it, and keeps the fields beside it on
  # the last subject that read. Typing the name or description leaves the rows as they are.
  defp preview(socket, params) do
    query = Map.get(params, "query") || socket.assigns.form[:query].value || ""
    values = Map.get(params, "values") || socket.assigns.form[:values].value || %{}
    team = socket.assigns.current_team

    if socket.assigns[:ran] == {query, values} do
      socket
    else
      socket
      |> assign(ran: {query, values}, subject: subject(query) || socket.assigns.subject)
      |> assign_preview(Report.page(query, team, values, socket.assigns.now))
    end
  end

  defp assign_preview(socket, {:ok, %View{} = view}) do
    rows = Enum.take(view.result.rows, @preview_rows)
    view = %{view | result: %{view.result | rows: rows, totals: nil}}

    assign(socket,
      view: view,
      records: ReportRecords.load(view.result, socket.assigns.current_team, socket.assigns.now),
      query_error: nil
    )
  end

  defp assign_preview(socket, {:error, %Error{} = error}),
    do: assign(socket, view: nil, query_error: Error.text(error))

  defp subject(query) do
    case Parser.parse(query) do
      {:ok, %{from: from}} -> Catalog.subject(from)
      {:error, _error} -> nil
    end
  end

  # A tile, or a header that sorts, in the preview: a pick, as a menu's change is.
  def handle_event("pick", %{"name" => name, "value" => value}, socket) do
    values = Map.put(socket.assigns.form[:values].value || %{}, name, value)

    handle_event(
      "change",
      %{"report" => Map.put(socket.assigns.params, "values", values)},
      socket
    )
  end

  # A change by hand, kept as the person's draft. While AI answers, the query is read
  # only, since its answer replaces it; a pick still changes the preview.
  def handle_event("change", %{"report" => params}, socket) do
    params = fold_values(params)

    params =
      if socket.assigns.ai_pending,
        do: Map.put(params, "query", socket.assigns.form[:query].value),
        else: params

    {:noreply, socket |> change(params) |> keep_draft()}
  end

  # Rename keeps the name and description as they were, for Cancel.
  def handle_event("rename", _params, socket) do
    form = socket.assigns.form
    from = %{"name" => form[:name].value || "", "about" => form[:about].value || ""}
    {:noreply, assign(socket, renaming: true, rename_from: from)}
  end

  def handle_event("rename_keep", _params, socket),
    do: {:noreply, assign(socket, renaming: false, rename_from: nil)}

  def handle_event("rename_cancel", _params, socket) do
    params =
      socket.assigns.params
      |> Map.merge(fields_params(socket.assigns.form))
      |> Map.merge(socket.assigns.rename_from || %{})

    {:noreply, socket} = handle_event("change", %{"report" => params}, socket)
    {:noreply, assign(socket, renaming: false, rename_from: nil)}
  end

  # Close's Discard changes: the draft goes, and so does the page.
  def handle_event("close", _params, socket) do
    %{current_user: user, current_team: team, saved: saved} = socket.assigns
    SaveDraft.discard(user, {team, saved})

    said =
      if saved,
        do: "Discarded your changes to #{saved.name}.",
        else: "Discarded your new report."

    {:noreply, socket |> put_flash(:info, said) |> push_navigate(to: cancel_path(team, saved))}
  end

  # Discards the draft and opens the page again: the saved report, or a blank New report.
  def handle_event("start_over", _params, socket) do
    %{current_user: user, current_team: team, saved: saved} = socket.assigns
    SaveDraft.discard(user, {team, saved})

    {to, said} =
      if saved,
        do:
          {~p"/teams/#{team}/reports/#{saved.id}/edit",
           "Started over. #{saved.name} is as saved."},
        else: {~p"/teams/#{team}/reports/new", "Started over."}

    {:noreply, socket |> put_flash(:info, said) |> push_navigate(to: to)}
  end

  def handle_event("show_query", _params, socket),
    do: {:noreply, assign(socket, query_open: true)}

  def handle_event("hide_query", _params, socket),
    do: {:noreply, assign(socket, query_open: false)}

  def handle_event("write_own", _params, socket),
    do: {:noreply, assign(socket, starting: false, query_open: true)}

  def handle_event("ask", %{"ai" => %{"ask" => ask}, "test" => _test}, socket) do
    if test?() and socket.assigns.ai_pending == nil,
      do: {:noreply, start_ask(socket, test_words(ask, socket.assigns.ai_asks), test: true)},
      else: {:noreply, socket}
  end

  def handle_event("ask", %{"ai" => %{"ask" => ask}}, socket) do
    case String.trim(ask) do
      "" -> {:noreply, socket}
      _ask when socket.assigns.ai_pending != nil -> {:noreply, socket}
      ask -> {:noreply, start_ask(socket, ask)}
    end
  end

  def handle_event("cancel_ask", _params, socket) do
    pending = socket.assigns.ai_pending

    {:noreply,
     socket
     |> cancel_async(:ai_ask)
     |> assign(ai_pending: nil, ai_form: ask_form((pending && pending.ask) || ""))
     |> put_flash(:info, "Stopped. Nothing changed.")}
  end

  # A suggested next ask goes in the box, to change or send.
  def handle_event("suggest", %{"ask" => ask}, socket),
    do: {:noreply, assign(socket, ai_form: ask_form(ask))}

  # A failed ask runs again in its place.
  def handle_event("ask_again", %{"id" => id}, socket) do
    case Enum.split_with(socket.assigns.ai_asks, &(to_string(&1.id) == id and &1[:failed])) do
      {[failed], rest} when socket.assigns.ai_pending == nil ->
        {:noreply, socket |> assign(ai_asks: rest) |> start_ask(failed.ask, test: failed.test?)}

      _other ->
        {:noreply, socket}
    end
  end

  def handle_event("undo_ask", %{"id" => id}, socket) do
    case Enum.split_while(socket.assigns.ai_asks, &(to_string(&1.id) != id)) do
      {_newer, [ask | older]} ->
        params =
          socket.assigns.params
          |> Map.merge(fields_params(socket.assigns.form))
          |> Map.merge(ask.before)

        {:noreply,
         socket
         |> change(params)
         |> assign(ai_asks: older)
         |> keep_draft()
         |> put_flash(:info, "Undone. The query is back to before that ask.")}

      {_all, []} ->
        {:noreply, socket}
    end
  end

  # Someone saved the report after this page or its draft started: the first Save report
  # says so and saves nothing, and the next replaces their version.
  def handle_event("save", %{"report" => params}, socket) do
    params = fold_values(params)
    %{current_team: team, saved: saved, base: base} = socket.assigns
    current = saved && (SavedReport.get(team, saved.id) || saved)

    if base(current) == base do
      save_report(socket, params)
    else
      {:noreply,
       socket
       |> assign(saved: current, base: base(current))
       |> keep_draft()
       |> put_flash(
         :error,
         "Not saved. #{saved_by(team, current)} saved #{current.name} after you started. " <>
           "Save report again to replace their version, or Start over to keep it."
       )}
    end
  end

  defp save_report(socket, params) do
    %{current_team: team, current_user: user, saved: saved} = socket.assigns

    agent = ai_agent(socket.assigns.ai_asks)

    case SaveReport.call(team, user, saved, params, socket.assigns.now, agent) do
      {:ok, report} ->
        {:noreply, push_navigate(socket, to: ~p"/teams/#{team}/reports/#{report.id}")}

      {:error, changeset} ->
        renaming =
          Keyword.has_key?(changeset.errors, :name) or Keyword.has_key?(changeset.errors, :about)

        {:noreply,
         socket
         |> assign(renaming: socket.assigns.renaming or renaming, rename_from: nil)
         |> assign_form(changeset)
         |> preview(params)}
    end
  end

  # A save after an ask that changed the report is from AI's draft.
  defp ai_agent(asks), do: if(Enum.any?(asks, & &1.undo?), do: Reports.ai_agent())

  def handle_async(:ai_ask, {:ok, result}, socket) do
    {:noreply,
     socket |> ask_done(result) |> assign(ai_pending: nil) |> keep_draft() |> refresh_ai()}
  end

  # Stop already put the words back.
  def handle_async(:ai_ask, {:exit, {:shutdown, :cancel}}, socket), do: {:noreply, socket}

  def handle_async(:ai_ask, {:exit, _reason}, socket) do
    {:noreply,
     socket |> ask_done({:error, :unreachable}) |> assign(ai_pending: nil) |> keep_draft()}
  end

  # The ask runs beside the page, with the visit's earlier asks.
  # `test: true` is Test's made-up ask (AIWriting.test_ask/2), with no call to Claude.
  defp start_ask(socket, ask, opts \\ []) do
    test? = Keyword.get(opts, :test, false)
    %{current_team: team, current_user: user, form: form, ai_asks: asks} = socket.assigns
    report = report_fields(form)

    earlier = earlier(asks, [:ask, :note])

    now = DateTime.utc_now()
    pending = %{ask: ask, before: fields_params(form), test?: test?}

    {socket, test} = count_test(socket, test?)

    socket
    |> assign(ai_pending: pending, ai_form: ask_form(""))
    |> start_async(:ai_ask, fn ->
      if test do
        test_ask(ask, test)
      else
        AskAI.call(team, user, ReportJob.build(team, report, ask, now, earlier), now)
      end
    end)
  end

  # The query, and a new report's name and description.
  defp ask_done(socket, {:ok, %{query: query, note: note} = result}) do
    sent =
      %{"query" => query, "name" => result.name, "about" => result.about}
      |> Map.reject(fn {_key, value} -> is_nil(value) end)

    params =
      socket.assigns.params |> Map.merge(fields_params(socket.assigns.form)) |> Map.merge(sent)

    socket
    |> change(params)
    |> assign(starting: false)
    |> add_ask(blank_or(note, nil), true, Map.get(result, :next, []))
  end

  defp ask_done(socket, {:unchanged, note}), do: ask_done(socket, {:unchanged, note, []})

  defp ask_done(socket, {:unchanged, note, next}),
    do: add_ask(socket, blank_or(note, "Nothing changed."), false, next)

  # A failed ask stays in the conversation, saying what went wrong, with Ask again.
  defp ask_done(socket, {:error, reason}) do
    pending = socket.assigns.ai_pending

    entry = %{
      id: System.unique_integer([:positive]),
      ask: pending.ask,
      before: pending.before,
      test?: pending.test?,
      note: nil,
      undo?: false,
      next: [],
      failed: failed(reason, "query")
    }

    assign(socket, ai_asks: [entry | socket.assigns.ai_asks])
  end

  # The conversation, newest first. `undo?` is false for an ask that changed nothing.
  # `next` is what AI suggests asking after it.
  defp add_ask(socket, note, undo?, next) do
    pending = socket.assigns.ai_pending

    entry = %{
      id: System.unique_integer([:positive]),
      ask: pending.ask,
      before: pending.before,
      note: note,
      undo?: undo?,
      next: next
    }

    assign(socket, ai_asks: [entry | socket.assigns.ai_asks])
  end

  # Whether asks are left, now that this one counted.
  defp refresh_ai(socket) do
    %{current_team: team, current_user: user} = socket.assigns
    assign(socket, ai: AskAI.check(team, user, DateTime.utc_now()))
  end

  # The query's mistake goes on its field as you type, as Save would put it there.
  defp change(socket, params) do
    socket = socket |> assign(params: params) |> preview(params)
    report = socket.assigns.saved || %SavedReport{}
    changeset = report |> SavedReport.changeset(params) |> Map.put(:action, :validate)

    changeset =
      if socket.assigns.query_error,
        do: Ecto.Changeset.add_error(changeset, :query, socket.assigns.query_error),
        else: changeset

    assign_form(socket, changeset)
  end

  # The name, description, and query, as the form holds them.
  # The form as the page opened, which Not saved yet compares a new report with.
  defp assign_opened(socket, changeset) do
    socket = assign_form(socket, changeset)
    assign(socket, opened: report_fields(socket.assigns.form))
  end

  # Not saved yet: a new report once it differs from how it opened (a blank one opens
  # with a sample query, a copy with the built-in's), or a saved one that differs.
  defp unsaved?(%{saved: nil, form: form, opened: opened}), do: report_fields(form) != opened

  defp unsaved?(%{saved: saved, form: form}),
    do: report_fields(form) != Map.new(~w(name about query)a, &{&1, Map.get(saved, &1) || ""})

  defp report_fields(form), do: Map.new(~w(name about query)a, &{&1, form[&1].value || ""})

  defp fields_params(form),
    do: form |> report_fields() |> Map.new(fn {key, value} -> {Atom.to_string(key), value} end)

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Reports" path={~p"/teams/#{@current_team}/reports"} />
      <:item
        :if={@saved}
        label={@saved.name}
        path={~p"/teams/#{@current_team}/reports/#{@saved.id}"}
      />
      <:item label={@page_title} />
    </.breadcrumbs>
    <.ai_editor id="report-editor" ai?={ai_column?(assigns)} column_id="report-ai">
      <:head>
        <h1 id="report-title" class="title mb-2">{title(@form, @page_title)}</h1>
        <p :if={!@starting and about(@form)} id="report-about" class="lead">{about(@form)}</p>
        <.page_actions :if={!@starting and !@renaming} id="report-actions">
          <:action>
            <.a id="report-rename" href="#" phx-click="rename">Rename</.a>
          </:action>
          <:action :if={query_toggle?(assigns) and !query_shown?(assigns)}>
            <.a id="report-show-query" href="#" phx-click="show_query">Show query</.a>
          </:action>
          <:action :if={query_toggle?(assigns) and query_shown?(assigns)}>
            <.a id="report-hide-query" href="#" phx-click="hide_query">Hide query</.a>
          </:action>
        </.page_actions>
      </:head>
      <:column>
        <.ai_writing
          id="report-ai"
          ai={@ai}
          form={@ai_form}
          pending={@ai_pending}
          asks={@ai_asks}
          label="Ask AI"
          button="Ask"
          closed={ai_closed_text(@ai)}
          sees={ai_sees()}
          start_over={@draft_at && start_over_question(@saved)}
        >
          A change, or a question about the report.
        </.ai_writing>
      </:column>

      <section :if={@starting} id="report-start" class="measure mb-8">
        <.ai_writing
          id="report-ai"
          ai={@ai}
          form={@ai_form}
          pending={@ai_pending}
          asks={@ai_asks}
          label="Describe the report you want"
          button="Write it"
          closed={ai_closed_text(@ai)}
          sees={ai_sees()}
        >
          For example: members who haven't attended in a year, or a chart of incidents by month.
        </.ai_writing>
        <h2 class="subheading mt-8">Or start from a built-in report</h2>
        <p class="hint mb-3">A click opens a copy to change. No ask is spent.</p>
        <ul id="report-start-list" class="action-list report-start-list">
          <li :for={report <- BuiltIn.starters(@current_team)} id={"report-start-#{report.slug}"}>
            <.a navigate={~p"/teams/#{@current_team}/reports/new?from=#{report.slug}"}>{report.name}</.a>
            <span :if={chart_icon(report)} class="report-start-chart">
              <.icon name={chart_icon(report)} size={:sm} />Chart
            </span>
          </li>
        </ul>
        <p class="mt-3">
          <.a id="report-start-all" navigate={~p"/teams/#{@current_team}/reports?show=built-in"}>{all_built_in(
            @current_team
          )}</.a>
        </p>
        <p class="action mt-8">
          <.a id="report-write-own" href="#" phx-click="write_own">Write the query yourself</.a>
        </p>
      </section>
      <.form for={@form} id="report-form" phx-change="change" phx-submit="save">
        <.error_summary form={@form} />
        <div
          :if={@renaming and !@rename_from}
          id="report-names"
          phx-mounted={JS.focus(to: "#report_name")}
        >
          <.name_fields form={@form} />
        </div>
        <%!-- Rename: the name and description in a dialog over the page, inside the form
        so they save with it. Escape or Cancel puts them back. --%>
        <dialog
          :if={@rename_from}
          id="report-rename-dialog"
          class="confirm-dialog"
          phx-hook="AskDialog"
          phx-mounted={JS.ignore_attributes(["open"])}
          data-cancel-event="rename_cancel"
          aria-labelledby="report-rename-question"
        >
          <h2 id="report-rename-question" class="confirm-dialog-question">Rename the report</h2>
          <p>The new name shows once you save the report.</p>
          <div data-part="fields" class="confirm-dialog-fields">
            <.name_fields form={@form} />
          </div>
          <div class="confirm-dialog-actions">
            <.button id="report-rename-keep" type="button" variant={:primary} phx-click="rename_keep">
              Rename
            </.button>
            <.button
              id="report-rename-cancel"
              type="button"
              value="cancel"
              phx-click="rename_cancel"
            >
              Cancel
            </.button>
          </div>
        </dialog>
        <div :if={!@renaming} id="report-names-hidden" hidden>
          <.name_fields form={@form} />
        </div>
        <div id="report-body" class={@starting && "hidden"}>
          <.input
            :if={change_field?(assigns)}
            field={@form[:change]}
            type="text"
            label="What changed (optional)"
            maxlength={SavedReport.max_change()}
          >
            One line in the report's History.
          </.input>

          <.input
            field={@form[:query]}
            field_class={!query_shown?(assigns) && "hidden"}
            type="textarea"
            label="Query"
            rows="9"
            class="font-mono"
            phx-debounce="300"
            spellcheck="false"
            readonly={@ai_pending != nil}
          >
            Write :year for a value you pick each time it runs. For one member, use their ID: member.ref_id = '112'.
          </.input>
          <.field_buttons
            :if={query_shown?(assigns) and !@rename_from}
            subject={@subject}
            context={@context}
            team={@current_team}
          />

          <.report_value
            :for={value <- (@view && @view.values) || []}
            value={value}
            id={"report-form-value-#{value.name}"}
            name={"report[values][#{value.name}]"}
          />
          <input
            :for={{name, value} <- picks(@view)}
            type="hidden"
            name={"report[values][#{name}]"}
            value={value}
          />

          <div :if={@view} id="report-preview">
            <.report_page
              id="report-preview"
              view={@view}
              records={@records}
              team={@current_team}
              now={@now}
              maps_app={@current_user.maps_app}
              count={preview_count(@view, query_shown?(assigns))}
            />
          </div>
        </div>
      </.form>
      <:bar>
        <.save_bar id="report-bar">
          <.button id="report-save" form="report-form" variant={:success} phx-disable-with="Saving…">
            Save report
          </.button>
          <.close_button
            id="report-close"
            path={cancel_path(@current_team, @saved)}
            ask={close_question(assigns)}
            keep={@draft_at != nil}
          />
          <.unsaved
            id="report-unsaved"
            unsaved={unsaved?(assigns)}
            kept={@draft_at != nil}
            saving={@ai_pending != nil}
            rev={@rev}
          />
        </.save_bar>
      </:bar>
    </.ai_editor>
    """
  end

  attr :subject, :map, required: true
  attr :context, :any, required: true
  attr :team, :any, required: true

  # The subject's fields under the query, SAR Duty's own and then the team's custom
  # fields, each a button that puts it where the cursor is; its title says what it is.
  defp field_buttons(assigns) do
    ~H"""
    <div id="report-fields" class="mb-6">
      <div class="label mb-1">Fields in {@subject.name}</div>
      <p class="hint mb-2">Click a field to add it where the cursor is.</p>
      <div
        id="report-field-list"
        phx-hook="InsertField"
        data-target="report_query"
        class="flex flex-wrap gap-2"
      >
        <.button
          :for={field <- shown_fields(@subject, @context)}
          id={field_id(field)}
          type="button"
          size={:sm}
          data-field={Expr.example(field)}
          title={field.about || field.label}
        >
          {Expr.example(field)}
        </.button>
      </div>
      <p class="hint mt-3">
        <.a id="report-language-link" href={~p"/agents/reports"} external={true}>How to write a report</.a>
        ·
        <.a id="report-charts-link" href={~p"/agents/reports" <> "#charts"} external={true}>What each chart takes</.a>
        ·
        <.a id="report-field-meanings" navigate={~p"/teams/#{@team}/settings/fields"}>What each field means</.a>
      </p>
    </div>
    """
  end

  defp shown_fields(subject, context) do
    {custom, own} = subject |> Catalog.shown_fields(context) |> Enum.split_with(& &1.custom)
    own ++ custom
  end

  defp field_id(%{custom: %{ids: ids}}), do: "custom-field-#{Enum.join(ids, "-")}"
  defp field_id(field), do: "field-#{field.name}"

  # Close's question, when closing loses something: a draft, changes, or a running ask.
  defp close_question(%{draft_at: nil, ai_pending: nil} = assigns) do
    if unsaved?(assigns),
      do: close_lost(assigns.saved, "Your changes go.", "Your new report goes.")
  end

  defp close_question(assigns),
    do:
      close_lost(
        assigns.saved,
        "Your changes and the conversation go.",
        "Your new report and the conversation go."
      )

  defp close_lost(nil, _changes, new), do: "Close without saving? #{new}"

  defp close_lost(saved, changes, _new),
    do: "Close without saving? #{changes} #{saved.name} stays as saved."

  # Start over's question: what goes, and what the report goes back to.
  defp start_over_question(nil), do: "Start over? Your new report and the conversation go."

  defp start_over_question(saved),
    do:
      "Start over? Your changes and the conversation go. #{saved.name} goes back to its saved version."

  defp ai_sees,
    do: "AI sees your team's field names, never its members or records."

  defp ai_closed_text(:ok), do: nil

  defp ai_closed_text({:error, reason}) do
    %{title: title, detail: detail} = failed(reason, "query")
    "#{title} #{detail}"
  end

  defp all_built_in(team) do
    team
    |> BuiltIn.for_team()
    |> length()
    |> Format.count(one: "The %d built-in report", many: "All %d built-in reports")
  end

  # The chart a built-in report ends with, as its icon, or nil.
  defp chart_icon(report) do
    case Parser.parse(report.query) do
      {:ok, %{chart: %{kind: kind}}} -> Map.get(@chart_icons, kind)
      _no_chart -> nil
    end
  end

  attr :form, :map, required: true

  defp name_fields(assigns) do
    ~H"""
    <.input field={@form[:name]} type="text" label="Name" maxlength="80" />
    <.input field={@form[:about]} type="text" label="Description" maxlength="200">
      One line under the name on Reports.
    </.input>
    """
  end

  # The name as it stands is the page's title; until there is one, New report.
  defp title(form, page_title), do: blank_or(form[:name].value, page_title)
  defp about(form), do: blank_or(form[:about].value, nil)

  defp blank_or(value, default) do
    case String.trim(value || "") do
      "" -> default
      text -> text
    end
  end

  # AI writes the query, so it can be folded; a mistake shows it.
  defp query_shown?(assigns), do: assigns.query_open or assigns.query_error != nil

  # Show query and Hide query, while AI writing writes it. A mistake keeps the query open,
  # so there is nothing to toggle then.
  defp query_toggle?(assigns), do: assigns.ai == :ok and assigns.query_error == nil

  # AI writing beside the report: open to the admin, past the blank start.
  defp ai_column?(assigns), do: assigns.ai != {:error, :off} and !assigns.starting

  # What changed, unless AI writes the History line.
  defp change_field?(assigns), do: assigns.saved != nil and !assigns.ai_line

  defp cancel_path(team, nil), do: ~p"/teams/#{team}/reports"
  defp cancel_path(team, saved), do: ~p"/teams/#{team}/reports/#{saved.id}"

  # The picks the preview's tiles and headers keep, as the form saves them.
  defp picks(nil), do: []

  defp picks(view) do
    switch = if view.switch, do: [{view.switch.name, view.switch.picked}], else: []
    sort = if view.sort, do: [{"sort", view.sort}], else: []
    switch ++ sort
  end

  # A period's From and To, folded into its pick (#1137).
  defp fold_values(%{"values" => values} = params) when is_map(values),
    do: %{params | "values" => fold_dates(values)}

  defp fold_values(params), do: params

  # The count and its period's days, how many show, and "runs as you type" while the
  # query shows: nothing to say about typing while it is folded.
  defp preview_count(view, typing?) do
    shown = length(view.result.rows)
    first = if view.total > shown, do: "shows the first #{Format.number(shown)}"
    typing = if typing?, do: "runs as you type"

    count = view |> ReportPage.count() |> ReportPage.with_dates(view)

    [count, first, typing]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end
end
