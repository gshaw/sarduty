defmodule Web.Org.TeamCollectionLive do
  use Web, :live_view_app_layout

  import Ecto.Query
  import Web.Components.StatSwitch
  import Web.Components.TeamRefresh

  alias App.Model.TaxCreditLetter
  alias App.Model.Team
  alias App.Repo
  alias App.ViewData.TeamSummary
  alias App.ViewModel.TeamListViewModel

  @views ["all", "not-refreshing", "id-cards-off", "untagged"]

  # An organization's first page (#512): one row per team, with counts and never its
  # people. Teams are found through the organization only.
  def mount(_params, _session, socket) do
    organization = socket.assigns.current_organization
    now = DateTime.utc_now()

    teams =
      Team
      |> where([t], t.organization_id == ^organization.id)
      |> order_by([t], asc: t.name)
      |> preload(:organization)
      |> Repo.all()

    letter_year = TaxCreditLetter.current_year(now, organization.timezone)

    socket =
      assign(socket,
        page_title: "Teams",
        teams: teams,
        now: now,
        letter_year: letter_year,
        members: TeamSummary.member_counts(teams, now),
        last_seen: TeamSummary.last_seen(teams, now),
        cards: TeamSummary.card_counts(),
        untagged: TeamSummary.untagged_counts(teams, now),
        letters: TeamSummary.letter_counts(teams, letter_year)
      )

    {:ok, socket}
  end

  def handle_params(params, _uri, socket) do
    view = TeamListViewModel.view(params, @views)
    assigns = socket.assigns

    socket =
      assign(socket,
        view: view,
        rows: Enum.filter(assigns.teams, &in_view?(&1, view, assigns)),
        counts:
          Map.new(@views, &{&1, Enum.count(assigns.teams, fn t -> in_view?(t, &1, assigns) end)})
      )

    {:noreply, socket}
  end

  # Each view's teams. The stat switch counts the same rows the table shows.
  defp in_view?(_team, "all", _assigns), do: true
  defp in_view?(team, "not-refreshing", _assigns), do: not_refreshing?(team)
  defp in_view?(team, "id-cards-off", _assigns), do: !team.id_cards_enabled
  defp in_view?(team, "untagged", assigns), do: Map.get(assigns.untagged, team.id, 0) > 0

  defp view_path(organization, view),
    do: ~p"/orgs/#{organization}?#{TeamListViewModel.query_params(view, @views)}"

  @doc "The views, for the stat switch: its value and label."
  def views,
    do: [
      {"all", "All"},
      {"not-refreshing", "Not refreshing"},
      {"id-cards-off", "ID cards off"},
      {"untagged", "Untagged activities"}
    ]

  def render(assigns) do
    ~H"""
    <h1 class="title">Teams</h1>
    <.page_actions id="teams-actions" primary>
      <:action
        :if={@current_user.is_admin}
        id="add-team"
        navigate={~p"/orgs/#{@current_organization}/teams/new"}
      >
        Add team
      </:action>
    </.page_actions>

    <.empty_state :if={@teams == []} id="no-teams" title="No teams yet">
      A SAR Duty site admin adds {@current_organization.short_name}'s teams.
    </.empty_state>

    <.stat_switch :if={@teams != []} id="team-views" label="Teams">
      <:view
        :for={{view, label} <- views()}
        id={"team-view-#{view}"}
        patch={view_path(@current_organization, view)}
        current={@view == view}
        count={@counts[view]}
      >
        {label}
      </:view>
    </.stat_switch>

    <.empty_state
      :if={@teams != [] and @rows == []}
      id="no-matching-teams"
      title={empty_title(@view)}
    >
      {empty_text(@view)}
    </.empty_state>

    <.table
      :if={@rows != []}
      id="teams"
      rows={@rows}
      row_id={&"team-#{&1.id}"}
      class="table-striped"
    >
      <:col :let={team} label="Team">
        <div class="media">
          <img
            src={Web.TeamController.logo_url(team, :square)}
            width="32"
            height="32"
            class="size-8 rounded"
            alt=""
          />
          <div>
            <.a
              id={"team-#{team.id}-name"}
              navigate={~p"/orgs/#{@current_organization}/teams/#{team}"}
            >{team.name}</.a>
          </div>
        </div>
      </:col>
      <:col :let={team} label="Members" class="max-md:hidden">
        <span id={"team-#{team.id}-members"}>{Map.get(@members, team.id, 0)}</span>
      </:col>
      <:col :let={team} label="Last seen" class="whitespace-nowrap">
        <span id={"team-#{team.id}-last-seen"}>
          {Service.Format.days_ago(@last_seen[team.id], @now, team.timezone) || "Never"}
        </span>
      </:col>
      <:col :let={team} label="Refresh">
        <.team_refresh team={team} id={"team-#{team.id}-refresh"} />
      </:col>
      <:col :let={team} label="ID cards" class="max-md:hidden">
        <span id={"team-#{team.id}-cards"}>
          {if team.id_cards_enabled, do: Map.get(@cards, team.id, 0), else: "Off"}
        </span>
      </:col>
      <:col :let={team} label="Untagged activities" class="max-md:hidden">
        <span id={"team-#{team.id}-untagged"}>{count_or_none(@untagged[team.id])}</span>
      </:col>
      <:col :let={team} label={"Tax credit letters, #{@letter_year}"} class="max-md:hidden">
        <span id={"team-#{team.id}-letters"}>{count_or_none(@letters[team.id])}</span>
      </:col>
    </.table>

    <dl :if={@teams != []} id="team-notes" class="mt-8 max-w-3xl text-sm">
      <dt>Last seen</dt>
      <dd>The last time a team admin opened one of the team's pages.</dd>
      <dt>Refresh</dt>
      <dd>
        SAR Duty refreshes each team every 10 minutes and again each night. "Not refreshed
        since" gives the last time that worked.
      </dd>
      <dt>Untagged activities</dt>
      <dd>
        Published activities this year with no hours tag, and last year's too from January to
        April. Their hours count on no tax credit letter.
      </dd>
      <dt>Adding a team</dt>
      <dd>
        A SAR Duty site admin adds and removes {@current_organization.short_name}'s teams. Reach them at <.a href="mailto:support@sarduty.com">support@sarduty.com</.a>.
      </dd>
    </dl>
    """
  end

  defp empty_title("not-refreshing"), do: "Every team is refreshing"
  defp empty_title("id-cards-off"), do: "Every team has ID cards on"
  defp empty_title("untagged"), do: "No untagged activities"

  defp empty_text("not-refreshing"), do: "A team shows here when its refresh stops working."
  defp empty_text("id-cards-off"), do: "A team shows here while its ID cards are off."

  defp empty_text("untagged"),
    do: "A team shows here when a published activity has no hours tag."

  defp count_or_none(nil), do: "None"
  defp count_or_none(0), do: "None"
  defp count_or_none(count), do: count
end
