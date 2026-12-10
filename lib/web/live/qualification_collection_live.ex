defmodule Web.QualificationCollectionLive do
  use Web, :live_view_app_layout

  import Ecto.Query

  import Web.Components.FilterBar
  import Web.Components.StatSwitch

  alias App.Adapter.D4H
  alias App.Model.Group
  alias App.Model.GroupMember
  alias App.Model.MemberQualificationAward
  alias App.Model.Qualification
  alias App.Model.Standing
  alias App.Model.Team
  alias App.Repo
  alias App.ViewModel.QualificationFilterViewModel
  alias Service.StringHelpers

  @views ["all", "organization", "team", "expiring"]

  # `?view=organization` and `team` split the list by owner (#652), shown only when the
  # team has an organization that owns some.
  def mount(_params, _session, socket) do
    organization_name = Team.organization_name(socket.assigns.current_team)

    {:ok,
     assign(socket,
       page_title: "Qualifications",
       organization_name: organization_name || "Your organization",
       has_organization?: organization_name != nil
     )}
  end

  # `?view=expiring` lists each current member's qualifications that run out within the
  # next `within` days, 60 by default, the dashboard's "awards expire" link (#205).
  # `q` searches either view, and `group` keeps the expiring awards of a group's members.
  def handle_params(params, _uri, socket) do
    case QualificationFilterViewModel.validate(params, @views) do
      {:ok, filter_options, changeset} ->
        {:noreply, assign_lists(socket, filter_options, changeset)}

      {:error, _} ->
        raise Web.Status.NotFound
    end
  end

  defp assign_lists(socket, filter_options, changeset) do
    current_team = socket.assigns.current_team
    q = filter_options.q || ""
    view = String.to_existing_atom(filter_options.view)
    now = DateTime.utc_now()
    until = DateTime.add(now, filter_options.within, :day)
    qualifications = list_qualifications_with_counts(current_team)
    in_view = owner_view(view, qualifications)
    expiring = MemberQualificationAward.expiring(current_team.id, now, until)
    matching = Enum.filter(in_view, &StringHelpers.matches?(&1.title, q))
    expiring_matching = filter_expiring(expiring, current_team, filter_options)

    # The tiles count the search and filters too (#935): a search shows on them where its
    # matches are. Whether there are any at all, for the empty states, counts everything.
    socket
    |> assign_owner_counts(qualifications, q)
    |> assign(
      filter_options: filter_options,
      view: view,
      q: q,
      form: to_form(changeset, as: "form"),
      expiring_count: length(expiring_matching),
      any_expiring?: expiring != [],
      qualifications: matching,
      expiring: expiring_matching,
      standings: Standing.by_member(current_team, Enum.map(expiring, & &1.member), now),
      shown_count: length(if view == :expiring, do: expiring_matching, else: matching)
    )
  end

  defp assign_owner_counts(socket, qualifications, q) do
    matching = Enum.filter(qualifications, &StringHelpers.matches?(&1.title, q))
    owned = owner_view(:organization, matching)

    assign(socket,
      any?: qualifications != [],
      all_count: length(matching),
      organization_count: length(owned),
      team_count: length(matching) - length(owned),
      split?: socket.assigns.has_organization? and owner_view(:organization, qualifications) != []
    )
  end

  defp owner_view(:organization, all), do: Enum.filter(all, & &1.organization_owned)
  defp owner_view(:team, all), do: Enum.reject(all, & &1.organization_owned)
  defp owner_view(_view, all), do: all

  defp filter_expiring(expiring, team, filter_options) do
    q = filter_options.q || ""
    group_member_ids = GroupMember.member_ids(team.id, filter_options.group)

    Enum.filter(
      expiring,
      &((StringHelpers.matches?(&1.member_name, q) or
           StringHelpers.matches?(&1.qualification, q)) and
          (is_nil(group_member_ids) or MapSet.member?(group_member_ids, &1.member_id)))
    )
  end

  def handle_event("change", %{"form" => form_params}, socket) do
    params = Map.put(form_params, "view", socket.assigns.filter_options.view)

    case QualificationFilterViewModel.validate(params, @views) do
      {:ok, filter_options, _changeset} ->
        path = qualifications_path(socket.assigns.current_team, filter_options)
        {:noreply, push_patch(socket, to: path, replace: true)}

      {:error, _} ->
        raise Web.Status.NotFound
    end
  end

  defp count_text(:expiring, count),
    do: Service.Format.count(count, one: "%d award expiring", many: "%d awards expiring")

  defp count_text(_view, count),
    do: Service.Format.count(count, one: "%d qualification", many: "%d qualifications")

  defp qualifications_path(team, filter_options, changes \\ []) do
    params =
      filter_options
      |> struct(changes)
      |> QualificationFilterViewModel.query_params("all")

    ~p"/teams/#{team}/qualifications?#{params}"
  end

  def render(assigns) do
    ~H"""
    <h1 class="title">{@page_title}</h1>
    <.page_actions id="qualifications-actions">
      <:add :if={D4H.records?(@current_team)}>
        <.button
          id="qualification-add"
          variant={:success}
          navigate={~p"/teams/#{@current_team}/qualifications/new"}
        >
          Add qualification
        </.button>
      </:add>
    </.page_actions>

    <.stat_switch label="Qualifications">
      <:view
        id="qualifications-all-link"
        patch={qualifications_path(@current_team, @filter_options, view: "all")}
        current={@view == :all}
        count={@all_count}
      >
        All
      </:view>
      <:view
        :if={@split?}
        id="qualifications-organization-link"
        patch={qualifications_path(@current_team, @filter_options, view: "organization")}
        current={@view == :organization}
        count={@organization_count}
      >
        {@organization_name}
      </:view>
      <:view
        :if={@split?}
        id="qualifications-team-link"
        patch={qualifications_path(@current_team, @filter_options, view: "team")}
        current={@view == :team}
        count={@team_count}
      >
        {@current_team.name}
      </:view>
      <:view
        id="qualifications-expiring-link"
        patch={qualifications_path(@current_team, @filter_options, view: "expiring")}
        current={@view == :expiring}
        count={@expiring_count}
      >
        Awards expiring in {Service.Format.days(@filter_options.within)}
      </:view>
    </.stat_switch>

    <.filter_bar
      for={@form}
      id="qualification_filter_form"
      count={count_text(@view, @shown_count)}
      repeats
      clear={qualifications_path(@current_team, %QualificationFilterViewModel{view: "#{@view}"})}
      path_fn={&qualifications_path(@current_team, @filter_options, &1)}
    >
      <:search field={@form[:q]} />
      <:filter
        :if={@view == :expiring}
        field={@form[:group]}
        label="Group"
        type="combobox"
        options={Group.kinds(@current_team)}
        default=""
      />
      <:filter
        :if={@view == :expiring}
        field={@form[:within]}
        label="Within"
        options={QualificationFilterViewModel.within_kinds()}
        default={"#{QualificationFilterViewModel.default_within()}"}
      />
    </.filter_bar>

    <.expiring_table
      :if={@view == :expiring}
      team={@current_team}
      expiring={@expiring}
      standings={@standings}
      none={!@any_expiring?}
      within={@filter_options.within}
    />

    <.table
      :if={@view != :expiring and @qualifications != []}
      id="qualification_collection"
      rows={@qualifications}
      row_id={&"qualification-#{&1.id}"}
      class="table-striped"
    >
      <:col :let={q} label="Qualification">
        <.qualification_cell qualification={q} team={@current_team} />
        <span :if={q.organization_owned and @view != :organization} class="hint">
          · {@organization_name}
        </span>
      </:col>
      <:col :let={q} label="Active" class="w-px whitespace-nowrap" align="right">
        {q.active_count}
      </:col>
      <:col :let={q} label="Expired" class="w-px whitespace-nowrap" align="right">
        {q.expired_count}
      </:col>
      <:col :let={q} label="All" class="w-px whitespace-nowrap" align="right">
        {q.active_count + q.expired_count}
      </:col>
    </.table>

    <.empty_state
      :if={@view == :all and !@any?}
      id="no-qualifications"
      title="No qualifications yet"
    >
      Qualifications come in with each refresh.
    </.empty_state>
    <.empty_state
      :if={@view != :expiring and @any? and @qualifications == []}
      id="no-matching-qualifications"
      title={if @q == "", do: "No qualifications of its own", else: "No qualifications match"}
    >
      {if @q == "", do: "Each one is #{@organization_name}'s.", else: "Change the search."}
    </.empty_state>
    <.empty_state
      :if={@view == :expiring and @any_expiring? and @expiring == []}
      id="no-matching-qualifications"
      title="No expiring awards match"
    >
      Change the search or the filters.
    </.empty_state>
    """
  end

  attr :team, :map, required: true
  attr :expiring, :list, required: true
  attr :standings, :map, required: true
  attr :none, :boolean, required: true, doc: "nothing expires, before the search and filters"
  attr :within, :integer, required: true, doc: "how many days ahead the view looks"

  defp expiring_table(assigns) do
    ~H"""
    <.table
      :if={@expiring != []}
      id="expiring_qualifications"
      rows={@expiring}
      row_id={&"expiring-#{&1.member_id}-#{&1.qualification_id}"}
      class="table-striped"
    >
      <:col :let={row} label="Member">
        <.member_cell
          member={row.member}
          team={@team}
          standing={@standings[row.member_id]}
          path={~p"/teams/#{@team}/members/#{row.member_id}/qualifications"}
        />
      </:col>
      <:col :let={row} label="Qualification">
        <.qualification_cell
          qualification={%{id: row.qualification_id, title: row.qualification}}
          team={@team}
        />
      </:col>
      <:col :let={row} label="Expires" class="w-px whitespace-nowrap">
        <.expires_cell value={row.ends_at} timezone={@team.timezone} />
      </:col>
    </.table>
    <.empty_state :if={@none} id="none-expiring" title="Nothing expiring">
      No awards expire in the next {Service.Format.days(@within)}.
    </.empty_state>
    """
  end

  defp list_qualifications_with_counts(team) do
    now = DateTime.utc_now()

    awards_by_qualification =
      MemberQualificationAward
      |> join(:inner, [a], q in assoc(a, :qualification))
      |> where([a, q], q.team_id == ^team.id)
      |> order_by([a], desc: a.starts_at)
      |> select([a], %{
        qualification_id: a.qualification_id,
        member_id: a.member_id,
        starts_at: a.starts_at,
        ends_at: a.ends_at
      })
      |> Repo.all()
      |> Enum.group_by(& &1.qualification_id)

    team.id
    |> Qualification.get_all()
    |> Enum.map(fn q ->
      {active, expired} =
        awards_by_qualification
        |> Map.get(q.id, [])
        |> MemberQualificationAward.split_by_member(now)

      %{
        id: q.id,
        title: q.title,
        organization_owned: q.organization_owned,
        active_count: length(active),
        expired_count: length(expired)
      }
    end)
  end
end
