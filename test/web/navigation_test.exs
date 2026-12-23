defmodule Web.NavigationTest do
  use ExUnit.Case, async: true

  alias App.Accounts.User
  alias App.Model.Member
  alias App.Model.Organization
  alias App.Model.Team
  alias Web.Navigation

  @team %Team{id: 1, name: "Squamish SAR", subdomain: "squamish", whiteboard_enabled: true}
  @pemberton %Team{id: 2, name: "Pemberton SAR", subdomain: "pemberton"}
  @wsara %Organization{id: 5, name: "Western SAR Association", short_name: "WSARA", slug: "wsara"}
  @nsara %Organization{
    id: 6,
    name: "Northern SAR Association",
    short_name: "NSARA",
    slug: "nsara"
  }

  defp keys(sections), do: Enum.map(sections, fn links -> Enum.map(links, & &1.key) end)
  defp current(sections), do: for(links <- sections, link <- links, link.current, do: link.key)

  defp team_sections(path, opts, team \\ @team),
    do: path |> Navigation.area(team) |> Navigation.sections(path, opts)

  describe "area/2" do
    test "a team's pages are its space, when the URL's team is the current team" do
      assert %{kind: :team, name: "Squamish SAR", team: @team} =
               Navigation.area("/teams/squamish/activities/7", @team)

      assert %{kind: :team} = Navigation.area("/teams/squamish/me", @team)
      assert Navigation.area("/teams/pemberton", @team) == nil
    end

    test "SAR Duty admin, account settings, and nothing elsewhere" do
      assert %{kind: :admin, name: "Adminland"} = Navigation.area("/admin/orgs/3", nil)
      assert %{kind: :settings, name: "Account settings"} = Navigation.area("/account", @team)
      assert Navigation.area("/", @team) == nil
      assert Navigation.area("/administrators", @team) == nil
      assert Navigation.area(nil, @team) == nil
    end
  end

  describe "outside_area/3" do
    test "logged out, the bar names nothing" do
      assert Navigation.outside_area(nil, @team, []) == nil
    end

    test "the team logging in lands on, then a member's team, then admin" do
      user = %User{is_admin: false}
      member = %Member{team: @pemberton}

      assert Navigation.outside_area(user, @team, [member]) ==
               %{kind: :team, name: "Squamish SAR", team: @team}

      assert Navigation.outside_area(user, nil, [member]).team == @pemberton
      assert %{kind: :admin} = Navigation.outside_area(%User{is_admin: true}, nil, [])
      assert Navigation.outside_area(user, nil, []) == nil
    end
  end

  describe "opens_team?/2" do
    test "a team admin, a member who logs in, or a SAR Duty admin; never logged out" do
      user = %User{is_admin: false}
      assigns = %{current_user: user, managed_teams: [], member_logins: []}

      assert Navigation.opens_team?(%{assigns | managed_teams: [@team]}, @team)
      assert Navigation.opens_team?(%{assigns | member_logins: [%Member{team_id: 1}]}, @team)
      assert Navigation.opens_team?(%{assigns | current_user: %User{is_admin: true}}, @team)
      refute Navigation.opens_team?(%{assigns | managed_teams: [@pemberton]}, @team)
      refute Navigation.opens_team?(%{assigns | current_user: nil}, @team)
    end
  end

  describe "sections/3" do
    test "a member sees Dashboard, Activities and Take attendance, Members and Milestones, Equipment, and Your membership and Get help" do
      sections = team_sections("/teams/squamish/me", member?: true)

      assert keys(sections) == [
               ["dashboard", "whiteboard"],
               ["activities", "take-attendance"],
               ["members", "milestones"],
               ["equipment"],
               ["me", "help"]
             ]

      assert [
               _dashboard,
               _activities,
               _people,
               _equipment,
               [
                 %{label: "Your membership", path: "/teams/squamish/me", current: true},
                 %{label: "Get help", path: "/teams/squamish/help", current: false} = help
               ]
             ] = sections

      assert help.href == "/teams/squamish/help?" <> URI.encode_query(from: "/teams/squamish/me")
    end

    test "a team admin who is a member sees all seven sections" do
      assert "/teams/squamish" |> team_sections(team_admin?: true, member?: true) |> keys() ==
               [
                 ["dashboard", "whiteboard"],
                 ["activities", "take-attendance", "templates"],
                 [
                   "members",
                   "milestones",
                   "groups",
                   "qualifications",
                   "endorsements",
                   "tax-credit-letters"
                 ],
                 ["equipment"],
                 ["reports"],
                 ["settings"],
                 ["me", "help"]
               ]
    end

    test "a SAR Duty site admin on a team they don't belong to sees sections 1 to 6, then Get help" do
      sections = team_sections("/teams/squamish", team_admin?: true)
      assert length(sections) == 7
      assert sections |> keys() |> List.last() == ["help"]
      refute "me" in (sections |> keys() |> List.flatten())
    end

    test "chores show with member logins and chores on" do
      refute "chores" in ("/teams/squamish"
                          |> team_sections([team_admin?: true], %{
                            @team
                            | member_logins: true
                          })
                          |> keys()
                          |> List.flatten())

      team = %{@team | member_logins: true, chores_enabled: true}
      sections = team_sections("/teams/squamish", [team_admin?: true], team)
      assert ["equipment", "chores"] in keys(sections)

      # Members log theirs on the same page (#645), after Equipment as team admins have it.
      sections = team_sections("/teams/squamish", [member?: true], team)
      assert ["equipment", "chores"] in keys(sections)
    end

    test "Checks follows Equipment and comes before Chores, for team admins and members (#407)" do
      refute "checks" in ("/teams/squamish"
                          |> team_sections(team_admin?: true)
                          |> keys()
                          |> List.flatten())

      team = %{@team | member_logins: true, chores_enabled: true, checklists_enabled: true}
      sections = team_sections("/teams/squamish", [team_admin?: true], team)
      assert ["equipment", "checks", "chores"] in keys(sections)

      sections = team_sections("/teams/squamish", [member?: true], team)
      assert ["equipment", "checks", "chores"] in keys(sections)
    end

    test "Whiteboard follows Dashboard once the team turns it on, while D4H has it on" do
      path = "/teams/squamish/whiteboard"

      assert [["dashboard", "whiteboard"] | _rest] =
               path |> team_sections(member?: true) |> keys()

      assert path |> team_sections(member?: true) |> current() == ["whiteboard"]

      for team <- [%{@team | whiteboard_enabled: false}, %{@team | d4h_whiteboard: false}] do
        assert [["dashboard"] | _rest] =
                 "/teams/squamish" |> team_sections([team_admin?: true], team) |> keys()
      end
    end

    # No Photos page (#1028): a member's photo lives on their ID card tab, and their own
    # on Your membership, so Member photos adds no link.
    test "Member photos adds no link, and Change photo keeps its member's page current" do
      team = %{@team | member_photos_enabled: true}

      for who <- [[team_admin?: true], [member?: true]] do
        keys = "/teams/squamish" |> team_sections(who, team) |> keys() |> List.flatten()
        refute "photos" in keys
      end

      assert "/teams/squamish/members/7/photo"
             |> team_sections([team_admin?: true], team)
             |> current() == ["members"]
    end

    test "On call follows Take attendance, for team admins and members, on every team with it on (#1267)" do
      team = %{@team | on_call_enabled: true, d4h_on_call: true}
      path = "/teams/squamish/on-call"

      sections = team_sections(path, [team_admin?: true], team)
      assert ["activities", "take-attendance", "on-call", "templates"] in keys(sections)
      assert current(sections) == ["on-call"]

      assert ["activities", "take-attendance", "on-call"] in keys(
               team_sections(path, [member?: true], team)
             )

      # D4H's answer changes nothing: none yet, as on every SAR Duty Records team, or off.
      for who <- [[team_admin?: true], [member?: true]] do
        on_call? = fn team ->
          "on-call" in ("/teams/squamish" |> team_sections(who, team) |> keys() |> List.flatten())
        end

        for d4h <- [true, false, nil] do
          assert on_call?.(%{team | d4h_on_call: d4h})
          refute on_call?.(%{team | on_call_enabled: false, d4h_on_call: d4h})
        end
      end
    end

    test "Safety reports follow Chores, for team admins and members, while D4H has them on (#841)" do
      team = %{@team | safety_reports_enabled: true}
      sections = team_sections("/teams/squamish", [team_admin?: true], team)
      assert ["equipment", "safety-reports"] in keys(sections)

      team = %{team | member_logins: true, chores_enabled: true}
      sections = team_sections("/teams/squamish", [team_admin?: true, member?: true], team)
      assert ["equipment", "chores", "safety-reports"] in keys(sections)

      member_keys = "/teams/squamish" |> team_sections([member?: true], team) |> keys()
      assert ["equipment", "chores", "safety-reports"] in member_keys

      for team <- [%{team | safety_reports_enabled: false}, %{team | d4h_safety_reports: false}] do
        keys = "/teams/squamish" |> team_sections([team_admin?: true], team) |> keys()
        refute "safety-reports" in List.flatten(keys)
      end
    end

    test "someone who is neither sees nothing" do
      assert team_sections("/teams/squamish", []) == []
    end

    test "activities' section is Activities, Take attendance, and Templates" do
      activity_keys = fn sections -> sections |> Enum.at(1) |> Enum.map(& &1.key) end

      sections = team_sections("/teams/squamish", team_admin?: true)
      assert activity_keys.(sections) == ["activities", "take-attendance", "templates"]
    end

    test "the first page is current only on itself; others on anything under them" do
      opts = [team_admin?: true, member?: true]
      assert current(team_sections("/teams/squamish", opts)) == ["dashboard"]
      assert current(team_sections("/teams/squamish/activities/7/tags", opts)) == ["activities"]
      assert current(team_sections("/teams/squamish/templates/3", opts)) == ["templates"]

      assert current(team_sections("/teams/squamish/take-attendance", opts)) == [
               "take-attendance"
             ]

      assert current(team_sections("/teams/squamish/settings/admins", opts)) == ["settings"]
      assert current(team_sections("/teams/squamish/me/address", opts)) == ["me"]
      assert current(team_sections("/teams/squamish/members-x", opts)) == []
    end

    test "SAR Duty admin has two sections; account settings and pages outside an area none" do
      sections = "/admin/orgs" |> Navigation.area(nil) |> Navigation.sections("/admin/orgs")

      assert sections |> keys() |> List.last() == [
               "admin-admins",
               "admin-events",
               "admin-ai",
               "admin-integrations"
             ]

      assert length(sections) == 2
      assert current(sections) == ["admin-orgs"]

      assert "/account" |> Navigation.area(nil) |> Navigation.sections("/account") == []
      assert Navigation.sections(nil, "/") == []
    end
  end

  describe "switch_rows/4" do
    defp rows(rows), do: for(row <- rows, do: {row.label, row.current})

    test "each team once, A to Z, then SAR Duty admin and Style guide, the current one marked" do
      area = Navigation.area("/teams/squamish", @team)

      rows =
        Navigation.switch_rows(
          true,
          [@team],
          [%Member{team: @team}, %Member{team: @pemberton}],
          area
        )

      assert rows(rows) == [
               {"Pemberton SAR", false},
               {"Squamish SAR", true},
               {"SAR Duty", false},
               {"Adminland", false},
               {"Style guide", false}
             ]

      assert Enum.map(rows, & &1.path) ==
               ["/teams/pemberton", "/teams/squamish", "/", "/admin", "/styles"]

      assert Enum.map(rows, & &1.kind) == [:team, :team, :home, :admin, :styles]
    end

    test "one team still gets the switcher, for SAR Duty's home page (#779)" do
      area = Navigation.area("/teams/squamish/me", @team)

      assert rows(Navigation.switch_rows(false, [], [%Member{team: @team}], area)) ==
               [{"Squamish SAR", true}, {"SAR Duty", false}]

      assert rows(Navigation.switch_rows(true, [], [], Navigation.area("/admin", nil))) ==
               [{"SAR Duty", false}, {"Adminland", true}, {"Style guide", false}]
    end

    test "a team opened from Admin that isn't yours marks nothing" do
      area = Navigation.area("/teams/pemberton", @pemberton)
      rows = Navigation.switch_rows(true, [], [], area)

      assert rows(rows) == [
               {"SAR Duty", false},
               {"Adminland", false},
               {"Style guide", false}
             ]
    end
  end

  describe "an organization's space (#512)" do
    test "its pages are its area, when the URL's organization is the current one" do
      assert %{kind: :org, name: "Western SAR Association", short_name: "WSARA", team: nil} =
               Navigation.area("/orgs/wsara/settings/admins", nil, @wsara)

      assert Navigation.area("/orgs/nsara", nil, @wsara) == nil
      assert Navigation.area("/orgs/wsara", @team, nil) == nil
    end

    test "its sections are Teams and Forms, then Organization settings" do
      path = "/orgs/wsara/settings/hours-tags"
      sections = path |> Navigation.area(nil, @wsara) |> Navigation.sections(path)

      assert keys(sections) == [["org-teams", "org-forms"], ["org-settings"]]
      assert current(sections) == ["org-settings"]

      teams = "/orgs/wsara" |> Navigation.area(nil, @wsara) |> Navigation.sections("/orgs/wsara")
      assert current(teams) == ["org-teams"]

      path = "/orgs/wsara/forms/3/edit"
      forms = path |> Navigation.area(nil, @wsara) |> Navigation.sections(path)
      assert current(forms) == ["org-forms"]
    end

    test "the switcher lists your organizations after your teams, before SAR Duty admin" do
      area = Navigation.area("/orgs/wsara", nil, @wsara)
      rows = Navigation.switch_rows(true, [@team], [], [@wsara, @nsara], area)

      assert Enum.map(rows, &{&1.kind, &1.key, &1.current}) == [
               {:team, "team-squamish", false},
               {:org, "org-nsara", false},
               {:org, "org-wsara", true},
               {:home, "home", false},
               {:admin, "admin", false},
               {:styles, "styles", false}
             ]
    end

    test "an organization admin with no team gets their organization, then the home page" do
      area = Navigation.area("/orgs/wsara", nil, @wsara)

      rows = Navigation.switch_rows(false, [], [], [@wsara], area)
      assert Enum.map(rows, & &1.kind) == [:org, :home]
    end

    test "outside every area, the bar names their first organization after member teams" do
      user = %User{is_admin: true}

      assert %{kind: :org, organization: @wsara} =
               Navigation.outside_area(user, nil, [], [@wsara, @nsara])

      assert %{kind: :team, team: @team} =
               Navigation.outside_area(user, nil, [%Member{team: @team}], [@wsara])
    end
  end

  describe "person/3" do
    test "the member's name and its initials" do
      user = %User{email: "sam@example.com"}

      assert Navigation.person(user, %Member{name: "Sam Rivera Jones"}, []) == %{
               name: "Sam Rivera Jones",
               email: "sam@example.com",
               initials: "SJ"
             }

      assert %{name: "Sam Rivera"} =
               Navigation.person(user, nil, [%Member{name: "Sam Rivera", team: @team}])
    end

    test "with no member anywhere, the initials come from the email" do
      assert %{name: nil, initials: "GS"} =
               Navigation.person(%User{email: "gerry_shaw@example.com"}, nil, [])

      assert %{initials: "A"} = Navigation.person(%User{email: "avery@example.com"}, nil, [])
    end
  end
end
