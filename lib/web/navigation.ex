defmodule Web.Navigation do
  @moduledoc """
  Where a page sits, for the top bar and the side navigation (#312, #406). A page is in one
  area: a team's space, an organization's space (#512), Adminland, or Account
  settings. The bar names the area, with the team switcher on it, and the side navigation
  lists the area's pages in sections. Who you are on the team decides which sections you
  see.

  Pure: the layout passes in what the page assigned. See docs/navigation.md.
  """

  use Phoenix.VerifiedRoutes,
    endpoint: Web.Endpoint,
    router: Web.Router,
    statics: Web.static_paths()

  alias App.Model.Organization
  alias App.Model.Team

  @doc """
  The page's area, or nil outside one, from its path. A team's pages need the URL's team
  as `current_team`, as the team pages' hook assigns it, and an organization's pages its
  `current_organization`. `%{kind: :team | :org | :admin | :settings, name:, team:}`; an
  organization's also has `organization:` and the `short_name` the phone bar shows.
  """
  def area(path, current_team, current_organization \\ nil)

  def area(nil, _current_team, _current_organization), do: nil

  def area(path, current_team, current_organization) do
    case String.split(path, "/", trim: true) do
      ["orgs", slug | _rest] ->
        if match?(%Organization{slug: ^slug}, current_organization),
          do: org_area(current_organization)

      ["admin" | _rest] ->
        %{kind: :admin, name: "Adminland", team: nil}

      ["account"] ->
        %{kind: :settings, name: "Account settings", team: nil}

      ["teams", subdomain | _rest] ->
        if match?(%Team{subdomain: ^subdomain}, current_team),
          do: %{kind: :team, name: current_team.name, team: current_team}

      _other ->
        nil
    end
  end

  @doc """
  The area's pages in sections, each a list of links, split by a divider and never
  headed. A section with nothing you can see is left out. Each link is
  `%{key:, label:, path:, current:, words:}`; the one for `path` is current, and `words`
  are what else search finds it by, each as search shows it (docs/search.md).

  On a team: `team_admin?` when you manage it, and `member?` when you log in as one of
  its members. No link has a count: what waits for a team admin is on the Dashboard's
  Needs attention, which leaves out their own (#698).
  """
  def sections(area, path, opts \\ [])

  def sections(%{kind: :team, team: team}, path, opts) do
    team_admin? = Keyword.get(opts, :team_admin?, false)
    member? = Keyword.get(opts, :member?, false)

    team_sections =
      cond do
        team_admin? ->
          team_admin_sections(team)

        member? ->
          member_sections(team)

        true ->
          []
      end

    # Your membership, then Get help (#780) for everyone on the team.
    last =
      if(member?, do: [me_link(team, team_admin?)], else: []) ++
        if(team_admin? or member?, do: [help_link(team, path)], else: [])

    [last | Enum.reverse(team_sections)]
    |> Enum.reverse()
    |> Enum.reject(&(&1 == []))
    |> mark_current(path)
  end

  def sections(%{kind: :org, organization: organization}, path, _opts) do
    mark_current(
      [
        [
          link("org-teams", "Teams", ~p"/orgs/#{organization}", exact: true),
          link("org-forms", "Forms", ~p"/orgs/#{organization}/forms")
        ],
        [link("org-settings", "Organization settings", ~p"/orgs/#{organization}/settings")]
      ],
      path
    )
  end

  def sections(%{kind: :admin}, path, _opts) do
    mark_current(
      [
        [
          link("admin-teams", "Teams", ~p"/admin", exact: true),
          link("admin-orgs", "Organizations", ~p"/admin/orgs")
        ],
        [
          link("admin-admins", "Admins", ~p"/admin/admins"),
          link("admin-events", "Events", ~p"/admin/events"),
          link("admin-ai", "AI writing", ~p"/admin/ai"),
          link("admin-integrations", "Integrations", ~p"/admin/integrations")
        ] ++
          if(App.Staging.on?(), do: [link("admin-outbox", "Outbox", ~p"/admin/outbox")], else: [])
      ],
      path
    )
  end

  def sections(_area, _path, _opts), do: []

  defp member_sections(team) do
    [
      dashboard_links(team),
      [activities_link(team), take_attendance_link(team)],
      member_links(team),
      equipment_links(team)
    ]
  end

  defp team_admin_sections(team) do
    [
      dashboard_links(team),
      activity_links(team),
      people_links(team),
      equipment_links(team),
      [
        link("reports", "Reports", ~p"/teams/#{team}/reports",
          words: ~w(export CSV spreadsheet statistics)
        )
      ],
      [link("settings", "Team settings", ~p"/teams/#{team}/settings")]
    ]
  end

  # Activities' pages for team admins, each its own link so Templates is easy to find.
  defp activity_links(team) do
    [
      activities_link(team),
      take_attendance_link(team),
      link("templates", "Templates", ~p"/teams/#{team}/templates")
    ]
  end

  # The Whiteboard page is where notes are posted and read in full (#515); the Dashboard
  # shows a line or 2 of them.
  defp dashboard_links(team) do
    [link("dashboard", "Dashboard", ~p"/teams/#{team}", exact: true)] ++
      if(Team.whiteboard?(team),
        do: [link("whiteboard", "Whiteboard", ~p"/teams/#{team}/whiteboard")],
        else: []
      )
  end

  defp activities_link(team) do
    link("activities", "Activities", ~p"/teams/#{team}/activities",
      words: ~w(incidents exercises events trainings callouts calendar drafts)
    )
  end

  # Always there, not only while an activity is on: links that come and go with the clock
  # make the menu harder to learn (#475).
  defp take_attendance_link(team) do
    link("take-attendance", "Take attendance", ~p"/teams/#{team}/take-attendance",
      words: ["scanner", "sign in", "QR code"]
    )
  end

  # Equipment is one page for everyone (#1250): members browse the gear, and team admins
  # also add and change it.
  defp equipment_links(team) do
    [
      link("equipment", "Equipment", ~p"/teams/#{team}/equipment",
        words: ~w(gear kit items inventory)
      )
    ] ++
      check_links(team) ++ chore_links(team) ++ safety_report_links(team)
  end

  # Checks is one page for everyone (#407), like Chores: members run checks and see their
  # own there, and team admins also get the checklists.
  defp check_links(team) do
    if Team.checklists?(team),
      do: [
        link("checks", "Checks", ~p"/teams/#{team}/checks", words: ~w(checklists inspections))
      ],
      else: []
  end

  # Chores is one page for everyone (#645): members log theirs there, and team admins
  # accept them. It shows with member logins and chores on. It shares Equipment's
  # section: chores are mostly equipment upkeep, and a section of one link looked lost.
  defp chore_links(team) do
    if Team.chores?(team),
      do: [link("chores", "Chores", ~p"/teams/#{team}/chores")],
      else: []
  end

  # Safety reports follow Chores (#841), one page for everyone: a member writes reports
  # there and sees only their own, since reports hold injuries and illness.
  defp safety_report_links(team) do
    if Team.safety_reports?(team),
      do: [
        link("safety-reports", "Safety reports", ~p"/teams/#{team}/safety-reports",
          words: ~w(injuries accidents)
        )
      ],
      else: []
  end

  # Certificates follow Qualifications on a team where members send them (#493).
  defp people_links(team) do
    member_links(team) ++
      [
        link("groups", "Groups", ~p"/teams/#{team}/groups", words: ~w(rules)),
        link("qualifications", "Qualifications", ~p"/teams/#{team}/qualifications",
          words: ~w(awards expiring courses tickets)
        )
      ] ++
      certificate_links(team) ++
      [
        link("endorsements", "Endorsements", ~p"/teams/#{team}/endorsements"),
        link("tax-credit-letters", "Tax credit letters", ~p"/teams/#{team}/tax-credit-letters",
          words: ~w(CRA)
        )
      ]
  end

  # The people pages members open too (#440).
  defp member_links(team) do
    [
      link("members", "Members", ~p"/teams/#{team}/members",
        words: ~w(people roster away retired)
      ),
      link("milestones", "Milestones", ~p"/teams/#{team}/milestones")
    ]
  end

  defp certificate_links(team) do
    if Team.certificates?(team),
      do: [link("certificates", "Certificates", ~p"/teams/#{team}/certificates")],
      else: []
  end

  # Your membership. A member's certificate form is under /certificates (#645), a page
  # members have no link to, so for them Your membership is current there too, as its
  # breadcrumbs say. Its words are what it shows, and Change contact details, which is
  # reached from it.
  defp me_link(team, team_admin?) do
    also = if team_admin?, do: [], else: [~p"/teams/#{team}/certificates"]

    link("me", "Your membership", ~p"/teams/#{team}/me", also: also, words: me_words(team))
  end

  defp me_words(team) do
    [
      "ID card",
      "details",
      "mobile",
      "phone",
      "address",
      "emergency contacts",
      "hours",
      "letters",
      "qualifications"
    ] ++
      if(Team.certificates?(team), do: ["certificates"], else: []) ++
      if(Team.member_photos?(team), do: ["photo"], else: []) ++
      if(team.id_cards_enabled, do: ["wallet"], else: [])
  end

  # Get help's link carries the page it was opened on, `?from=`, for its email; `path`
  # stays bare, so it is current on its own page and search finds it. Its words are the
  # ones people search for it by (#780). Not "admin", which team admins search for the
  # admin pages, or "report", which is for reports (#768).
  defp help_link(team, current) do
    path = ~p"/teams/#{team}/help"
    from = if current && current != path, do: "?" <> URI.encode_query(from: current), else: ""

    "help"
    |> link("Get help", path, words: ~w(help support contact question problem bug feedback))
    |> Map.put(:href, path <> from)
  end

  defp link(key, label, path, opts \\ []) do
    %{
      key: key,
      label: label,
      path: path,
      also: Keyword.get(opts, :also, []),
      exact: Keyword.get(opts, :exact, false),
      words: Keyword.get(opts, :words, []),
      current: false
    }
  end

  # An area's first page is current only on itself, since every page is under it; other
  # links are current on any page under them.
  defp mark_current(sections, path) do
    for links <- sections do
      Enum.map(links, &%{&1 | current: current?(&1, path)})
    end
  end

  defp current?(_link, nil), do: false
  defp current?(%{exact: true, path: path}, current), do: current == path

  defp current?(%{path: path, also: also}, current),
    do: Enum.any?([path | also], &(current == &1 or String.starts_with?(current, &1 <> "/")))

  @doc """
  The area the bar names on a page outside every area (home, terms, privacy) when logged
  in, so it looks as it does everywhere else: the team logging in lands on (the last you
  opened, or your first), else the team you log in to as a member, else your first
  organization, else Adminland for an admin; nil otherwise. Only for the bar's name:
  the page stays outside, so the switcher marks nothing. Pass the `current_team` the page
  assigned.
  """
  def outside_area(user, current_team, member_logins, organizations \\ [])

  def outside_area(nil, _current_team, _member_logins, _organizations), do: nil

  def outside_area(user, current_team, member_logins, organizations) do
    cond do
      current_team -> team_area(current_team)
      member = List.first(member_logins) -> team_area(member.team)
      organization = List.first(organizations) -> org_area(organization)
      user.is_admin -> %{kind: :admin, name: "Adminland", team: nil}
      true -> nil
    end
  end

  @doc """
  Whether the person logged in opens `team`'s pages: a SAR Duty admin, one of its team
  admins, or a member who logs in there. Takes the assigns every page's hook sets. A
  reminder's link (#444) names its team in the bar when they do, not the team they last
  opened.
  """
  def opens_team?(%{current_user: nil}, _team), do: false

  def opens_team?(assigns, team) do
    assigns.current_user.is_admin or
      Enum.any?(assigns.managed_teams, &(&1.id == team.id)) or
      Enum.any?(assigns.member_logins, &(&1.team_id == team.id))
  end

  defp team_area(team), do: %{kind: :team, name: team.name, team: team}

  # `team: nil`, since the layout reads the area's team.
  defp org_area(organization),
    do: %{
      kind: :org,
      name: organization.name,
      short_name: organization.short_name,
      organization: organization,
      team: nil
    }

  @doc """
  The team switcher's rows: each team where you're a team admin or a member, A to Z, one
  row per team, then each organization you're an organization admin of (#512), then SAR
  Duty's home page (#779), then "Adminland", "Style guide", and on a dev server "Outbox"
  last for SAR Duty admins, which the switcher sets apart. SAR Duty admins reach other organizations from
  Admin › Organizations. The area you're in is current; a team or organization opened as
  a SAR Duty admin that isn't yours marks nothing. The home page is always somewhere to
  go, so everyone logged in gets the switcher, even on one team.
  `[%{kind: :team | :org | :home | :admin | :styles | :outbox, key:, label:, path:, current:}]`.
  """
  def switch_rows(is_admin, managed_teams, member_logins, organizations \\ [], area) do
    teams = for team <- teams(managed_teams, member_logins), do: team_row(team, area)

    orgs =
      for organization <- Enum.sort_by(organizations, &String.downcase(&1.name)),
          do: org_row(organization, area)

    admin = if is_admin, do: [admin_row(area), styles_row()] ++ outbox_row(), else: []

    teams ++ orgs ++ [home_row()] ++ admin
  end

  defp team_row(team, area) do
    %{
      kind: :team,
      key: "team-" <> team.subdomain,
      label: team.name,
      path: ~p"/teams/#{team}",
      current: match?(%{kind: :team, team: %{id: id}} when id == team.id, area)
    }
  end

  defp org_row(organization, area) do
    %{
      kind: :org,
      key: "org-" <> organization.slug,
      label: organization.name,
      path: ~p"/orgs/#{organization}",
      current: match?(%{kind: :org, organization: %{id: id}} when id == organization.id, area)
    }
  end

  defp admin_row(area) do
    %{
      kind: :admin,
      key: "admin",
      label: "Adminland",
      path: ~p"/admin",
      current: match?(%{kind: :admin}, area)
    }
  end

  # The home page is no area, so it is never current.
  defp home_row do
    %{kind: :home, key: "home", label: "SAR Duty", path: "/", current: false}
  end

  # The style guide is no area, so it is never current.
  defp styles_row do
    %{kind: :styles, key: "styles", label: "Style guide", path: "/styles", current: false}
  end

  # The dev server's Outbox (docs/outbox.md), under the style guide. Never current.
  defp outbox_row do
    if Web.Layouts.dev_outbox?(),
      do: [%{kind: :outbox, key: "outbox", label: "Outbox", path: "/dev/outbox", current: false}],
      else: []
  end

  # Every team you manage or log in to as a member, once each, A to Z.
  defp teams(managed_teams, member_logins) do
    (managed_teams ++ Enum.map(member_logins, & &1.team))
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(&{String.downcase(&1.name), &1.id})
  end

  @doc """
  The person in the account menu: a name, when they log in as a member anywhere, their
  email, and initials for the avatar, from the name or else the email.
  `%{name:, email:, initials:}`.
  """
  def person(user, current_member, member_logins) do
    name =
      case current_member || List.first(member_logins) do
        %{name: name} when is_binary(name) and name != "" -> name
        _none -> nil
      end

    %{name: name, email: user.email, initials: initials(name || email_name(user.email))}
  end

  defp email_name(email), do: email |> String.split("@") |> List.first("")

  @doc ~s(A team's or organization's letters in its logo's place: "SF" for South Fraser SAR.)
  def team_initials(name) do
    name
    |> String.split(~r/\s+/, trim: true)
    |> Enum.take(2)
    |> Enum.map_join(&String.first/1)
    |> String.upcase()
  end

  @doc ~s(An avatar's letters: "Sam Rivera Jones" is "SJ", "gerry_shaw" is "GS".)
  def initials(text) do
    words = String.split(text || "", ~r/[\s._+-]+/, trim: true)

    [List.first(words), if(length(words) > 1, do: List.last(words))]
    |> Enum.reject(&is_nil/1)
    |> Enum.map_join(&String.first/1)
    |> String.upcase()
  end
end
