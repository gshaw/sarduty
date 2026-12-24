defmodule Web.SearchTest do
  use App.DataCase, async: true

  import App.DataFixtures

  alias App.Model.SavedReport
  alias Web.Components.TeamSettingsTabs
  alias Web.Navigation

  @now ~U[2026-10-23 19:00:00Z]

  # A new page for one record fails here until search finds its kind, or not_searched/0
  # says why it doesn't (#473).
  test "every team page for one record is searched or says why not" do
    record_pages =
      for %{path: path, metadata: %{phoenix_live_view: {view, _action, _opts, _extra}}} <-
            Web.Router.__routes__(),
          String.starts_with?(path, "/teams/:subdomain/"),
          path =~ ~r{/:(\w+_)?id$},
          uniq: true,
          do: view

    searched = Web.Search.live_views() |> Map.values() |> MapSet.new()
    skipped = Web.Search.not_searched() |> Map.keys() |> MapSet.new()

    for view <- record_pages do
      assert view in searched or view in skipped,
             "#{inspect(view)} opens one record: add its kind to Web.Search, or to not_searched/0 with a reason"
    end

    assert MapSet.disjoint?(searched, skipped)
    assert MapSet.subset?(skipped, MapSet.new(record_pages))
  end

  describe "run/3" do
    setup do
      team = team_fixture()
      member_fixture(team, %{name: "Rope Rider"})
      activity = activity_fixture(team, %{title: "Rope night"})
      %{team: team, activity: activity}
    end

    test "a team admin finds every kind, each with where it opens", %{
      team: team,
      activity: activity
    } do
      groups = search(team, "rope", team_admin?: true, member?: false)

      # The report is Hours in a tag, "such as rope".
      assert groups |> Enum.map(& &1.kind) |> Enum.sort() == [:activity, :member, :report]
      %{hits: [hit]} = Enum.find(groups, &(&1.kind == :activity))
      assert hit.path == "/teams/#{team.subdomain}/activities/#{activity.id}"
    end

    test "a member finds activities, members, and their pages (#440)", %{team: team} do
      groups = search(team, "rope", team_admin?: false, member?: true)
      assert groups |> Enum.map(& &1.kind) |> Enum.sort() == [:activity, :member]

      assert [%{kind: :page, hits: [%{title: "Your membership"}]}] =
               search(team, "membership", team_admin?: false, member?: true)
    end

    # Away is often leave: only team admins see it (#440). Retired comes from D4H, and Not
    # a person keeps a team account from passing for a teammate.
    test "a member sees another member's standing unless away", %{team: team} do
      away = member_fixture(team, %{name: "Sky Away"})
      away_period_fixture(away, ~D[2026-10-01], ~D[2026-12-31])
      member_fixture(team, %{name: "Sky Bot", not_a_person: true})
      member_fixture(team, %{name: "Sky Gone", d4h_status: "RETIRED"})

      standings = fn who ->
        [%{hits: hits}] = search(team, "sky", who)
        Map.new(hits, &{&1.title, &1.standing})
      end

      assert %{
               "Sky Away" => {:away, ~D[2026-12-31]},
               "Sky Bot" => :not_a_person,
               "Sky Gone" => :retired
             } = standings.(team_admin?: true, member?: false)

      assert standings.(team_admin?: false, member?: true) ==
               %{"Sky Away" => :active, "Sky Bot" => :not_a_person, "Sky Gone" => :retired}
    end

    test "pages a member doesn't see aren't found", %{team: team} do
      assert search(team, "tax credit", team_admin?: false, member?: true) == []

      assert [%{kind: :page, hits: [%{path: path}]}, %{kind: :report}] =
               search(team, "tax credit", team_admin?: true, member?: false)

      assert path == "/teams/#{team.subdomain}/tax-credit-letters"
    end

    test "a letter's ID opens the member's letter for its year (#970)", %{team: team} do
      member = member_fixture(team)
      letter = tax_credit_letter_fixture(member, %{year: 2025, code: "K7Q4M2XA9HVB3TN"})

      assert [%{kind: :document, hits: [hit]}] =
               search(team, "K7Q4M-2XA9H", team_admin?: true, member?: false)

      assert hit.id == letter.id
      assert hit.path == "/teams/#{team.subdomain}/tax-credit-letters/2025/members/#{member.id}"
    end
  end

  describe "Get help (#780)" do
    test "each of its words finds it, for a member and for a team admin" do
      team = team_fixture()

      for who <- [[team_admin?: false, member?: true], [team_admin?: true, member?: false]],
          word <- ~w(help support contact question problem bug feedback) do
        hits = for group <- search(team, word, who), hit <- group.hits, do: hit
        assert hit = Enum.find(hits, &(&1.title == "Get help")), "#{word} as #{inspect(who)}"
        assert hit.path == "/teams/#{team.subdomain}/help"
      end
    end

    test "admin and report don't find it" do
      team = team_fixture()

      for word <- ~w(admin report),
          group <- search(team, word, team_admin?: true, member?: false),
          hit <- group.hits do
        refute hit.title == "Get help"
      end
    end
  end

  describe "pages" do
    @admin [team_admin?: true, member?: false]
    @member [team_admin?: false, member?: true]

    test "a team admin finds each Team settings tab by its name, under Team settings" do
      team =
        team_fixture()
        |> Ecto.Changeset.change(member_logins: true, chores_enabled: true)
        |> Repo.update!()

      for tab <- TeamSettingsTabs.list(team), tab.key != :general do
        hit = page_hit(team, tab.label, @admin, tab.path)
        assert hit, "#{tab.label} isn't found"
        assert hit.line == "Team settings"
      end

      # The tab and the side navigation's Members page are both found, the page first.
      pages = team |> search("members", @admin) |> Enum.filter(&(&1.kind == :page))
      assert [%{hits: [%{title: "Members", path: members}, %{title: "Members"} | _rest]}] = pages

      assert members == "/teams/#{team.subdomain}/members"
    end

    test "Chore categories is found only when its tab shows" do
      team = team_fixture()

      refute page_hit(
               team,
               "chore categories",
               @admin,
               "/teams/#{team.subdomain}/settings/chore-categories"
             )
    end

    test "contacts, emails, and notifications find Notifications, never General" do
      team = team_fixture()
      settings = "/teams/#{team.subdomain}/settings"

      for words <- ["contacts", "emails", "notifications"] do
        assert page_hit(team, words, @admin, settings <> "/notifications"),
               "#{words} doesn't find Notifications"

        refute page_hit(team, words, @admin, settings), "#{words} finds General"
      end
    end

    # A Change page is a step from General, so its words find General (docs/search.md).
    test "a Change page's words find Team settings, never the Change page" do
      team = team_fixture()
      settings = "/teams/#{team.subdomain}/settings"

      for words <- [
            "logo",
            "access key",
            "time zone",
            "address",
            "legal name",
            "token"
          ] do
        assert page_hit(team, words, @admin, settings), "#{words} doesn't find Team settings"
      end

      steps = for step <- ~w(edit logo access-key), do: "#{settings}/#{step}"

      for words <- ["change", "change team", "change logo", "logo", "access key"],
          group <- search(team, words, @admin),
          hit <- group.hits do
        refute hit.path in steps, "#{words} found #{hit.path}"
      end
    end

    test "everyone finds Account settings by what it holds, not by reminders" do
      team = team_fixture()

      for who <- [@admin, @member],
          words <- ["account", "account settings", "passkey", "maps", "apple", "emails"] do
        assert page_hit(team, words, who, "/account"), "#{words} doesn't find Account settings"
      end

      refute page_hit(team, "reminders", @admin, "/account")
    end

    test "a member finds no Team settings tab" do
      team = team_fixture()

      for words <- ["admins", "features", "signer", "places", "logo", "access key", "time zone"],
          group <- search(team, words, @member),
          hit <- group.hits do
        refute String.contains?(hit.path, "/settings"), "#{words} found #{hit.path}"
      end
    end

    test "a member finds Your membership by what it shows and Change contact details" do
      team = team_fixture()
      me = "/teams/#{team.subdomain}/me"

      for words <- [
            "card",
            "id card",
            "phone",
            "mobile",
            "address",
            "emergency contacts",
            "contact details"
          ] do
        assert page_hit(team, words, @member, me), "#{words} doesn't find Your membership"
      end

      refute page_hit(team, "card", @admin, me)
    end
  end

  describe "the words people use for a page" do
    @on [
      member_logins: true,
      id_cards_enabled: true,
      certificates_enabled: true,
      member_photos_enabled: true,
      membership_letters_enabled: true,
      checklists_enabled: true,
      files_enabled: true,
      safety_reports_enabled: true
    ]

    @words %{
      "/me" => ~w(hours letters qualifications certificates photo wallet),
      "/take-attendance" => ["scanner", "sign in", "QR code"],
      "/activities" => ~w(incidents exercises events trainings callouts calendar drafts),
      "/members" => ~w(people roster away retired),
      "/groups" => ~w(rules),
      "/qualifications" => ~w(awards expiring courses tickets),
      "/equipment" => ~w(gear kit items inventory),
      "/checks" => ~w(checklists inspections),
      "/safety-reports" => ~w(injuries accidents),
      "/tax-credit-letters" => ~w(CRA),
      "/reports" => ~w(export CSV spreadsheet statistics),
      "/settings/signer" => ~w(letters tax president),
      "/settings/features" => [
        "checklists",
        "files",
        "photos",
        "safety reports",
        "membership letters"
      ],
      "/settings/admins" => ~w(access permissions)
    }

    setup do
      off = team_fixture(%{id_cards_enabled: false})
      %{off: off, on: team_fixture() |> Ecto.Changeset.change(@on) |> Repo.update!()}
    end

    test "each finds its page and says which word did", %{on: team} do
      for {page, words} <- @words, word <- words do
        hit = page_hit(team, word, [team_admin?: true, member?: true], team_path(team, page))
        assert hit, "#{word} doesn't find #{page}"
        assert hit.word == word
      end

      for word <- ~w(login password) do
        assert %{word: ^word} = page_hit(team, word, @member, "/account")
      end
    end

    test "a feature's words find only the Features tab while it is off", %{off: team} do
      both = [team_admin?: true, member?: true]
      features = team_path(team, "/settings/features")

      for word <- ~w(certificates photo wallet) do
        refute page_hit(team, word, both, team_path(team, "/me")), "#{word} finds /me"
      end

      for word <- @words["/settings/features"] do
        assert %{word: ^word} = page_hit(team, word, both, features)
        refute page_hit(team, word, @member, features), "a member finds Features by #{word}"
      end

      # Not "membership letters": Your membership has tax credit letters.
      for word <-
            ["safety reports"] ++
              ~w(checklists inspections injuries accidents wallet photos files),
          group <- search(team, word, both),
          group.kind != :report,
          hit <- group.hits do
        assert hit.path == features, "#{word} finds #{hit.path}"
      end
    end

    test "a page found by its name has no word", %{on: team} do
      assert %{word: nil} = page_hit(team, "members", @admin, team_path(team, "/members"))
    end

    test "words in two places are both named", %{on: team} do
      me = team_path(team, "/me")
      assert %{word: "emergency contacts, phone"} = page_hit(team, "contacts phone", @member, me)
      assert %{word: "ID card"} = page_hit(team, "membership id card", @member, me)
    end

    test "report finds the Reports page first, then Features for safety reports", %{off: team} do
      titles = for %{kind: :page, hits: hits} <- search(team, "report", @admin), do: hits
      assert titles |> List.flatten() |> Enum.map(& &1.title) == ["Reports", "Features"]
    end
  end

  describe "reports" do
    setup do
      team = team_fixture()

      mine =
        Repo.insert!(%SavedReport{
          team_id: team.id,
          name: "Crew list",
          about: "Zebra hours",
          query: "select title from groups"
        })

      %{team: team, mine: mine}
    end

    test "a team admin finds the team's own and built-in ones, by name or description", ctx do
      %{team: team, mine: mine} = ctx

      assert [%{kind: :report, more?: true, hits: [first | _] = hits} | _] =
               search(team, "hours", @admin)

      assert %{id: "hours-by-member", about: "Each member's" <> _} = first
      assert first.path == team_path(team, "/reports/hours-by-member")
      assert length(hits) == 5

      assert [%{hits: [hit]}] = search(team, "ZEBRA crew", @admin)
      assert hit.path == team_path(team, "/reports/#{mine.id}")

      assert Web.Search.more_path(:report, team, "hours") == team_path(team, "/reports?q=hours")
    end

    test "never another team's, a deleted one, or one for a feature that is off", ctx do
      other = team_fixture()
      assert search(other, "zebra", @admin) == []

      ctx.mine |> Ecto.Changeset.change(deleted_at: @now) |> Repo.update!()
      assert search(ctx.team, "zebra", @admin) == []
      refute ctx.team |> search("check log", @admin) |> Enum.any?(&(&1.kind == :report))
    end

    test "a description matches only where a word starts", %{team: team} do
      assert search(team, "ali", @admin) == []
    end

    test "a member finds Your membership, never a report", %{team: team} do
      assert [%{kind: :page, hits: [%{title: "Your membership", word: "hours"}]}] =
               search(team, "hours", @member)

      assert search(team, "zebra", @member) == []
      assert recent(team, ["report:hours-by-member"], @member) == []
    end

    test "both kinds of id are recent picks", %{team: team, mine: mine} do
      keys = ["report:hours-by-member", "report:#{mine.id}", "report:nope"]
      assert [%{hits: hits}] = recent(team, keys, @admin)
      assert Enum.map(hits, & &1.title) == ["Hours by member", "Crew list"]
    end
  end

  describe "chores" do
    setup do
      team = team_fixture()
      member = member_fixture(team, %{name: "Sam Rivera"})
      chore = chore_fixture(member, chore_category_fixture(team), %{description: "Truck wash"})
      %{team: team, chore: chore}
    end

    test "a team admin finds a chore by its words on a team with chores on", ctx do
      team =
        ctx.team
        |> Ecto.Changeset.change(member_logins: true, chores_enabled: true)
        |> Repo.update!()

      assert [%{kind: :chore, hits: [hit]}] =
               search(team, "wash", team_admin?: true, member?: false)

      assert hit.path == "/teams/#{team.subdomain}/chores/#{ctx.chore.id}"
      assert hit.member_name == "Sam Rivera"

      assert search(team, "wash", team_admin?: false, member?: true) == []
    end

    test "chores aren't found on a team with chores off", %{team: team} do
      assert search(team, "wash", team_admin?: true, member?: false) == []
      refute :chore in Web.Search.kinds(team, true, false)
    end
  end

  describe "safety reports (#841)" do
    test "a team admin finds the page and a report by its words; a member, neither report" do
      team =
        team_fixture()
        |> Ecto.Changeset.change(safety_reports_enabled: true)
        |> Repo.update!()

      report = safety_report_fixture(team, %{description: "Slipped on scree near the saddle."})

      assert page_hit(
               team,
               "safety reports",
               @admin,
               "/teams/#{team.subdomain}/safety-reports"
             )

      assert [%{kind: :safety_report, hits: [hit]}] = search(team, "scree", @admin)
      assert hit.path == "/teams/#{team.subdomain}/safety-reports/#{report.id}"

      team = team |> Ecto.Changeset.change(member_logins: true) |> Repo.update!()
      assert search(team, "scree", @member) == []
    end
  end

  describe "recent/3" do
    test "the picks this person can still open, newest first, from untrusted keys" do
      team = team_fixture()
      member = member_fixture(team, %{name: "Ali Here"})
      activity = activity_fixture(team, %{title: "Rope night"})

      keys = [
        "activity:#{activity.id}",
        "member:#{member.id}",
        "page:members",
        "member:x",
        "evil:1",
        "member",
        7
      ]

      admin = recent(team, keys, team_admin?: true, member?: false)

      assert [%{kind: :recent, hits: hits}] = admin
      assert Enum.map(hits, & &1.title) == ["Rope night", "Ali Here", "Members"]
      assert hd(hits).path == "/teams/#{team.subdomain}/activities/#{activity.id}"

      assert [%{hits: hits}] = recent(team, keys, team_admin?: false, member?: true)
      assert Enum.map(hits, & &1.title) == ["Rope night", "Ali Here", "Members"]

      assert recent(team, "not a list", team_admin?: true, member?: false) == []
    end
  end

  test "an All link opens the list with the search in place" do
    team = team_fixture()

    assert Web.Search.more_path(:member, team, "ali w") ==
             "/teams/#{team.subdomain}/members?q=ali+w&standing=all"

    assert Web.Search.more_path(:group, team, "x") == nil
  end

  defp team_path(team, page), do: "/teams/#{team.subdomain}#{page}"

  defp page_hit(team, query, who, path) do
    team
    |> search(query, who)
    |> Enum.find_value(fn group ->
      group.kind == :page && Enum.find(group.hits, &(&1.path == path))
    end)
  end

  defp recent(team, keys, who) do
    area = Navigation.area("/teams/#{team.subdomain}", team)
    sections = Navigation.sections(area, "/teams/#{team.subdomain}", who)
    Web.Search.recent(team, keys, Keyword.put(who, :sections, sections))
  end

  defp search(team, query, who) do
    area = Navigation.area("/teams/#{team.subdomain}", team)
    sections = Navigation.sections(area, "/teams/#{team.subdomain}", who)
    Web.Search.run(team, query, Keyword.merge(who, sections: sections, now: @now))
  end
end
