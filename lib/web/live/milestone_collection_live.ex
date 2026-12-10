defmodule Web.MilestoneCollectionLive do
  @moduledoc """
  The team's milestones (#389), drawn by its report (#1187): the tiles, filters, and pages
  are the clauses in `App.Report.Lists.milestones/0`, run by `App.Report.page/5`. Opens
  on the last 90 days, for thanking people at a meeting or in a newsletter. A member's
  sidebar links here filtered to them, over all time. Members open it too (#440): it
  comes from attendance they see already. The cells and Save as report stay here.
  """

  use Web, {:live_view_app_layout, access: :team, view_events: ["change"]}

  import Web.Components.ReportPage

  alias App.Model.Milestone
  alias App.Model.Standing
  alias App.Repo
  alias App.Report
  alias App.Report.Error
  alias App.Report.Lists
  alias App.ViewData.ReportRecords
  alias Service.Format
  alias Web.Components.MilestoneList
  alias Web.Components.ReportPage

  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: "Milestones")}
  end

  def handle_params(params, _uri, socket) do
    %{current_team: team, team_admin?: team_admin?} = socket.assigns
    now = DateTime.utc_now()
    given = Map.drop(params, ["subdomain"])

    case Report.page(Lists.milestones().query, team, given, now) do
      {:ok, view} ->
        {:noreply,
         assign(socket,
           view: with_milestones_tile(view),
           rows: rows(view, team, team_admin?, now),
           form: ReportPage.controls_form(view),
           path_fn: &ReportPage.path(view, ~p"/teams/#{team}/milestones", &1),
           save_path:
             ~p"/teams/#{team}/reports/new?#{Map.put(view.params, "list", "milestones")}",
           csv_path: ~p"/teams/#{team}/reports/milestones/csv?#{Map.delete(view.params, "page")}"
         )}

      # The list's own text failing is a bug, not a bad URL; a test runs it.
      {:error, error} ->
        raise "Milestones' report: #{Error.text(error)}"
    end
  end

  def render(assigns) do
    ~H"""
    <h1 class="title">{@page_title}</h1>

    <.report_page
      id="milestone"
      view={@view}
      records={%{}}
      team={@current_team}
      now={nil}
      path_fn={@path_fn}
      form={@form}
      count={Format.count(@view.total, one: "%d milestone", many: "%d milestones")}
      icon={&tile_icon/1}
      combobox={["member"]}
      save_path={@team_admin? && @save_path}
      csv_path={@team_admin? && @csv_path}
    >
      <:table>
        <.table
          :if={@rows != []}
          id="milestones"
          rows={@rows}
          row_id={&"milestones-#{&1.member.id}-#{&1.kind}-#{&1.count}"}
          class="table-striped"
        >
          <:col :let={milestone} label="Date" class="w-px whitespace-nowrap">
            <.date_cell value={milestone.reached} timezone={@current_team.timezone} />
          </:col>
          <:col :let={milestone} label="Member">
            <.member_cell
              member={milestone.member}
              team={@current_team}
              standing={milestone.standing}
            />
          </:col>
          <%!-- The kind's icon, as on its count; not on a phone, where the column would overflow. --%>
          <:col :let={milestone} label="Milestone" class="whitespace-nowrap">
            <span class="icon-label">
              <.icon
                name={MilestoneList.icon_name(milestone.kind)}
                size={:sm}
                class="text-text-muted max-md:hidden"
              />
              {milestone.title}
            </span>
          </:col>
          <%!-- Plain text: which activity tipped a total over a line is chance (/styles). --%>
          <:col :let={milestone} label="Activity" class="max-md:hidden">
            {milestone.activity && milestone.activity.title}
          </:col>
        </.table>

        <.empty_state :if={@rows == []} id="no-milestones" title="No milestones match">
          Change the filters, or select All under Period.
        </.empty_state>
      </:table>
    </.report_page>
    """
  end

  def handle_event("change", %{"values" => values}, socket) do
    path = socket.assigns.path_fn.([{:page, nil} | Map.to_list(values)])
    {:noreply, push_patch(socket, to: path, replace: true)}
  end

  # The rows hold the members' and activities' ids and the milestone's text, which names
  # its kind and count; the cells read the members, each standing as the viewer sees it.
  defp rows(view, team, team_admin?, now) do
    records = ReportRecords.names(view.result, team, Repo)
    members = Map.get(records, :member, %{})
    activities = Map.get(records, :activity, %{})
    standings = Standing.visible_by_member(team, Map.values(members), now, team_admin?)
    by_title = by_title()

    for [reached, member_id, title, activity_id] <- view.result.rows do
      {kind, count} = Map.fetch!(by_title, title)

      %{
        reached: reached,
        member: Map.fetch!(members, member_id),
        standing: standings[member_id],
        kind: kind,
        count: count,
        title: title,
        activity: activity_id && Map.fetch!(activities, activity_id)
      }
    end
  end

  defp by_title,
    do:
      Map.new(Milestone.every(), fn {kind, count} ->
        {MilestoneList.title(%{kind: kind, count: count}), {kind, count}}
      end)

  defp with_milestones_tile(%{switch: switch} = view) do
    tiles =
      Enum.map(switch.tiles, fn
        %{value: "all"} = tile -> %{tile | label: "Milestones"}
        tile -> tile
      end)

    %{view | switch: %{switch | tiles: tiles}}
  end

  defp tile_icon("all"), do: nil
  defp tile_icon(kind), do: kind |> String.to_existing_atom() |> MilestoneList.icon_name()
end
