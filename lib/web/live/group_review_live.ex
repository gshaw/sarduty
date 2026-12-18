defmodule Web.GroupReviewLive do
  use Web, :live_view_app_layout

  alias App.Model.Group
  alias App.Model.Team
  alias App.Operation.ApplyGroupRuleChanges
  alias App.Operation.BuildGroupRulePreview
  alias App.Worker.RefreshTeamDataWorker

  def mount(_params, _session, socket) do
    if connected?(socket),
      do: Phoenix.PubSub.subscribe(App.PubSub, Team.topic(socket.assigns.current_team.id))

    {:ok, socket}
  end

  def handle_params(params, _uri, socket) do
    group = Group.find!(socket.assigns.current_team, params["id"])

    socket =
      socket
      |> assign(:page_title, "Review changes")
      |> assign(:group, group)
      |> load_preview()

    {:noreply, socket}
  end

  def handle_info({:team_refreshed, team_id}, socket) do
    team = Team.get!(team_id)

    if Team.refresh_state(team.d4h_refresh_result) == :ok,
      do: {:noreply, socket |> assign(:current_team, team) |> load_preview()},
      else: {:noreply, assign(socket, :current_team, team)}
  end

  # The team's other news is for the activity pages and the Dashboard.
  def handle_info({:activity_changed, _id}, socket), do: {:noreply, socket}
  def handle_info({:item_files_changed, _item, _model}, socket), do: {:noreply, socket}
  def handle_info({:synced, _lists}, socket), do: {:noreply, socket}
  def handle_info(:to_do_changed, socket), do: {:noreply, socket}

  def handle_event("select", params, socket) do
    {:noreply, assign(socket, :selected, params |> selected_ids() |> MapSet.new())}
  end

  def handle_event("refresh", _params, socket) do
    team = socket.assigns.current_team

    RefreshTeamDataWorker.enqueue(team)

    {:noreply, assign(socket, :current_team, %{team | d4h_refresh_result: "Refreshing"})}
  end

  def handle_event("apply", params, socket) do
    %{current_team: team, current_user: user, group: group} = socket.assigns
    group_path = ~p"/teams/#{team}/groups/#{group.id}"

    case ApplyGroupRuleChanges.call(team, group, user, selected_ids(params)) do
      {:ok, %{applied: applied, failed: 0}} ->
        {:noreply,
         socket
         |> put_flash(:info, "Sent #{count_changes(applied)}.")
         |> push_navigate(to: group_path)}

      {:ok, %{applied: applied, failed: failed}} ->
        message =
          "Sent #{count_changes(applied)}. #{count_changes(failed)} did not go " <>
            "through. See Recent changes for why."

        {:noreply, socket |> put_flash(:error, message) |> push_navigate(to: group_path)}

      {:error, :no_team_key} ->
        {:noreply,
         put_flash(socket, :error, "Save your team's access key in team settings first.")}

      {:error, :rules_broken} ->
        {:noreply, put_flash(socket, :error, "Fix the group's rules first.")}
    end
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Groups" path={~p"/teams/#{@current_team}/groups"} />
      <:item label={@group.title} path={~p"/teams/#{@current_team}/groups/#{@group.id}"} />
      <:item label="Review changes" />
    </.breadcrumbs>

    <h1 class="title">Review changes</h1>
    <p class="lead">
      Clear the box next to anyone you want to skip. SAR Duty sends the changes right away,
      with your team's access key.
    </p>

    <div id="data-age" class="flex items-center gap-4 mb-4 text-sm">
      <span :if={refreshing?(@current_team)}>
        <.spinner>Refreshing…</.spinner>
      </span>
      <span :if={failed?(@current_team)} id="refresh-error" class="text-danger-text">
        {String.replace_prefix(@current_team.d4h_refresh_result, "Error: ", "Cannot refresh: ")}
      </span>
      <span :if={!refreshing?(@current_team) && App.Model.Team.d4h_updated_at(@current_team)}>
        Refreshed {Service.Format.minutes_ago(
          App.Model.Team.d4h_updated_at(@current_team),
          DateTime.utc_now(),
          @current_team.timezone
        )}
      </span>
      <.button
        id="refresh"
        variant={:link}
        size={:sm}
        phx-click="refresh"
        disabled={refreshing?(@current_team)}
      >
        Refresh
      </.button>
    </div>

    <p
      :if={is_nil(@current_team.d4h_access_key)}
      id="no-team-key"
      class="callout mb-4"
    >
      Sending changes needs your team's access key.
      <.a navigate={~p"/teams/#{@current_team}/settings/access-key"}>Save it on Access key.</.a>
    </p>

    <p
      :if={@preview.problems != []}
      id="rule-broken"
      class="callout mb-4"
    >
      The group's rules need fixing first. The group's page says what to fix.
    </p>

    <.form for={%{}} id="review-form" phx-change="select" phx-submit="apply">
      <.review_list
        id="review-remove"
        title="Remove from group"
        title_class="text-danger-text"
        rows={@preview.to_remove}
        standings={@standings}
        team={@current_team}
        selected={@selected}
      />
      <.review_list
        id="review-add"
        title="Add to group"
        title_class="text-success-text"
        rows={@preview.to_add}
        standings={@standings}
        team={@current_team}
        selected={@selected}
      />

      <p
        :if={@preview.to_add == [] && @preview.to_remove == []}
        id="no-changes"
        class="text-text-muted mb-4"
      >
        No changes. The group matches its rules.
      </p>

      <.form_actions>
        <.button
          id="apply"
          variant={:primary}
          disabled={MapSet.size(@selected) == 0 || is_nil(@current_team.d4h_access_key)}
          phx-disable-with="Sending…"
        >
          Send {count_changes(MapSet.size(@selected))}
        </.button>
        <.button id="review-cancel" navigate={~p"/teams/#{@current_team}/groups/#{@group.id}"}>Cancel</.button>
      </.form_actions>
    </.form>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :title_class, :string, required: true
  attr :rows, :list, required: true
  attr :standings, :map, required: true
  attr :team, :map, required: true
  attr :selected, :any, required: true

  defp review_list(assigns) do
    ~H"""
    <div :if={@rows != []} class="mb-4">
      <h2 class={["font-semibold mb-2", @title_class]}>{@title}</h2>
      <.row_count count={length(@rows)} noun="members" id={"#{@id}-count"} />
      <.table id={@id} rows={@rows} row_id={&"#{@id}-#{&1.member.id}"} class="table-striped">
        <:col :let={row} label="" class="w-px" select_all>
          <input
            type="checkbox"
            id={"select-#{row.member.id}"}
            name="member_ids[]"
            value={row.member.id}
            checked={MapSet.member?(@selected, row.member.id)}
          />
        </:col>
        <:col :let={row} label="Member" class="md:w-1/3">
          <.member_cell
            member={row.member}
            team={@team}
            standing={@standings[row.member.id]}
            label_for={"select-#{row.member.id}"}
          />
        </:col>
        <:col :let={row} label="Why">{row.reason}</:col>
      </.table>
    </div>
    """
  end

  defp load_preview(socket) do
    %{current_team: team, group: group} = socket.assigns
    context = BuildGroupRulePreview.load(team)
    preview = BuildGroupRulePreview.preview(context, team, group)
    everyone = Enum.map(preview.to_remove ++ preview.to_add, & &1.member.id)

    socket
    |> assign(:preview, preview)
    |> assign(:standings, context.standings)
    |> assign(:selected, MapSet.new(everyone))
  end

  # Member ids from the form. ApplyGroupRuleChanges ignores any the plan doesn't list.
  defp selected_ids(params) do
    params
    |> Map.get("member_ids", [])
    |> List.wrap()
    |> Enum.flat_map(fn id ->
      case Integer.parse(id) do
        {id, ""} -> [id]
        _ -> []
      end
    end)
  end

  defp count_changes(n), do: Service.Format.count(n, one: "%d change", many: "%d changes")

  defp refreshing?(team), do: Team.refresh_state(team.d4h_refresh_result) == :refreshing
  defp failed?(team), do: Team.refresh_state(team.d4h_refresh_result) == :failed
end
