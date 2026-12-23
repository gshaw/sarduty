defmodule Web.ActivityCollectionLive do
  @moduledoc """
  Activities, drawn by its report (#784): the tiles, search, filters, sorts, and pages
  are the clauses in `App.Report.Lists.activities/0`, run by `App.Report.page/4`. The
  cells, Add activity, and Save as report stay here.
  """
  use Web, {:live_view_app_layout, access: :team, view_events: ["change"]}

  import Web.Components.ActivityTable
  import Web.Components.ReportPage

  alias App.Model.Activity
  alias App.Model.Attendance
  alias App.Model.Team
  alias App.Report
  alias App.Report.Error
  alias App.Report.Lists
  alias App.ViewData.ReportRecords
  alias Web.Components.ReportPage

  def mount(_params, _session, socket) do
    if connected?(socket),
      do: Phoenix.PubSub.subscribe(App.PubSub, Team.topic(socket.assigns.current_team.id))

    {:ok, assign(socket, page_title: "Activities", reload_pending?: false)}
  end

  # Members open it too (#406) and get the same list, filters, and default as a team
  # admin. Team admins also get Add activity and Save as report.
  def handle_params(params, _uri, socket),
    do: {:noreply, load(socket, Map.drop(params, ["subdomain"]))}

  defp load(socket, given) do
    team = socket.assigns.current_team
    now = DateTime.utc_now()

    case Report.page(Lists.activities().query, team, given, now) do
      {:ok, view} ->
        view = without_chores_tile(view, team)
        activities = activities(view, team, now)

        assign(socket,
          given: given,
          view: view,
          activities: activities,
          counts: need_counts(team, activities),
          form: ReportPage.controls_form(view),
          path_fn: &ReportPage.path(view, ~p"/teams/#{team}/activities", &1),
          save_path: ~p"/teams/#{team}/reports/new?#{Map.put(view.params, "list", "activities")}",
          csv_path: ~p"/teams/#{team}/reports/activities/csv?#{Map.delete(view.params, "page")}"
        )

      # The list's own text failing is a bug, not a bad URL; a test runs it.
      {:error, error} ->
        raise "Activities' report: #{Error.text(error)}"
    end
  end

  def render(assigns) do
    ~H"""
    <h1 class="title">Activities</h1>
    <.page_actions id="activities-actions" primary>
      <:action
        :if={@team_admin?}
        id="activity-add"
        navigate={~p"/teams/#{@current_team}/activities/new"}
      >
        Add activity
      </:action>
      <:action id="activity-calendar" navigate={~p"/teams/#{@current_team}/activities/calendar"}>
        Calendar
      </:action>
    </.page_actions>

    <.report_page
      id="activity"
      view={@view}
      records={%{}}
      team={@current_team}
      now={nil}
      path_fn={@path_fn}
      form={@form}
      save_path={@team_admin? && @save_path}
      csv_path={@team_admin? && @csv_path}
      marker={&marker/1}
    >
      <:table>
        <.activity_table
          :if={@activities != []}
          rows={@activities}
          sort={@view.sort}
          path_fn={@path_fn}
          team={@current_team}
          counts={@counts}
        />
        <.empty_state
          :if={@activities == []}
          id="no-matching-activities"
          title="No activities match"
        >
          Change the search or the filters.
        </.empty_state>
      </:table>
    </.report_page>
    """
  end

  def handle_event("change", %{"values" => values}, socket) do
    path = socket.assigns.path_fn.([{:page, nil} | Map.to_list(values)])
    {:noreply, push_patch(socket, to: path, replace: true)}
  end

  # A burst of replies after an Ask is one reload (#1183).
  def handle_info({:activity_changed, _id}, socket), do: {:noreply, reload_soon(socket)}

  def handle_info({:synced, lists}, socket) do
    if Activity.synced?(lists),
      do: {:noreply, reload_soon(socket)},
      else: {:noreply, socket}
  end

  # The Dashboard's news, on the same team topic.
  def handle_info({:team_refreshed, _id}, socket), do: {:noreply, socket}
  def handle_info({:item_files_changed, _item, _model}, socket), do: {:noreply, socket}
  def handle_info(:to_do_changed, socket), do: {:noreply, socket}

  def handle_info(:reload_activities, socket),
    do: {:noreply, socket |> assign(reload_pending?: false) |> load(socket.assigns.given)}

  @reload_after Application.compile_env(:sarduty, [__MODULE__, :reload_after_ms], 1000)

  defp reload_soon(%{assigns: %{reload_pending?: true}} = socket), do: socket

  defp reload_soon(socket) do
    Process.send_after(self(), :reload_activities, @reload_after)
    assign(socket, reload_pending?: true)
  end

  # The rows hold the activities' ids; the cells read the activities, with their logged
  # time.
  defp activities(view, team, now) do
    records = view.result |> ReportRecords.load(team, now) |> Map.get(:activity, %{})

    view.result.rows
    |> Enum.map(fn [id | _] -> Map.fetch!(records, id) end)
    |> Activity.put_logged_minutes(team.id)
  end

  # Chores only on a team that logs them, or once had chore activities in this view.
  defp without_chores_tile(%{switch: switch} = view, team) do
    chores? =
      Team.chores?(team) or Enum.any?(switch.tiles, &(&1.value == "chores" and &1.count > 0))

    tiles = Enum.reject(switch.tiles, &(&1.value == "chores" and not chores?))
    %{view | switch: %{switch | tiles: tiles}}
  end

  # Each kind's tile has its marker, as the rows show it.
  defp marker("all"), do: nil
  defp marker(kind), do: kind

  # The counts for the badges after a title (#447), for activities with Enough at or Full at.
  defp need_counts(team, activities) do
    case for a <- activities, a.enough_at || a.full_at, do: a.id do
      [] -> %{}
      ids -> Attendance.reply_counts(team, ids)
    end
  end
end
