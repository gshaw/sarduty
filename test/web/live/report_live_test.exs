defmodule Web.ReportLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Operation.SaveReport
  alias App.Report.BuiltIn

  @every_report %{member_photos_enabled: true, checklists_enabled: true}

  test "Reports lists the built-in reports, and each opens", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture(%{team: @every_report})
    conn = log_in_user(conn, user)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/reports")

    for report <- BuiltIn.all() do
      assert has_element?(lv, "#report-#{report.slug}", report.name)
    end

    assert has_element?(lv, "#report-hours-by-member", "Attendance")

    lv |> element("#report-hours-by-member a") |> render_click()
    assert_redirect(lv, ~p"/teams/#{team}/reports/hours-by-member")
  end

  test "the counts show all, built-in, or the team's own, and the columns sort", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture(%{team: @every_report})

    {:ok, mine} =
      SaveReport.call(team, user, nil, %{
        "name" => "Aardvark list",
        "query" => "select title from groups"
      })

    conn = log_in_user(conn, user)
    total = length(BuiltIn.all()) + 1

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/reports")
    assert has_element?(lv, "#report-view-all", "#{total}")
    assert has_element?(lv, "tbody#reports tr:first-child", "Aardvark list")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/reports?show=team")
    assert has_element?(lv, "#report-#{mine.id}")
    refute has_element?(lv, "#report-hours-by-member")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/reports?show=built-in")
    refute has_element?(lv, "#report-#{mine.id}")
    assert has_element?(lv, "#report-hours-by-member", "SAR Duty")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/reports?sort=shows")
    assert has_element?(lv, "tbody#reports tr:first-child", "Activities")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/reports?sort=date-")
    assert has_element?(lv, "tbody#reports tr:first-child", "Aardvark list")
  end

  test "the search filters the list and its counts, by name or description", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()

    {:ok, mine} =
      SaveReport.call(team, user, nil, %{
        "name" => "Zoë's list",
        "about" => "Rope hours",
        "query" => "select title from groups"
      })

    conn = log_in_user(conn, user)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/reports?q=hours&sort=date-")
    assert has_element?(lv, "#report_filter_form input[type=search][value=hours]")
    assert has_element?(lv, "#report-#{mine.id}")
    assert has_element?(lv, "#report-busiest-incidents")
    refute has_element?(lv, "#report-vehicle-use")
    assert has_element?(lv, "#report-view-team", "1")

    lv |> element("#report_filter_form") |> render_change(%{"form" => %{"q" => " zoe "}})
    assert_patch(lv, ~p"/teams/#{team}/reports?#{[sort: "date-", q: "zoe"]}")
    assert has_element?(lv, "#report-view-all", "1")
    assert has_element?(lv, "#report-view-built-in", "0")

    lv |> element("#report-view-built-in") |> render_click()
    assert has_element?(lv, "#no-matching-reports")
    refute has_element?(lv, "#reports-empty")

    lv |> element("#report_filter_form-summary a") |> render_click()
    assert has_element?(lv, "#report-vehicle-use")
  end

  test "search's All reports link opens the list filled in", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}")
    lv |> element("#search-form") |> render_change(%{q: "hours"})

    assert has_element?(lv, "#search-hit-report-hours-by-member", "Each member's attended hours")
    lv |> element("#search-more-report") |> render_click()
    assert_redirect(lv, ~p"/teams/#{team}/reports?q=hours")

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}")
    lv |> element("#search-form") |> render_change(%{q: "presid"})
    html = lv |> element("#search-hit-page-settings-signer") |> render()
    assert html =~ "Team settings · <b>Presid</b>ent"
  end

  test "Your team's with none says how to make one", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/reports?show=team")
    assert has_element?(lv, "#reports-empty")
  end

  test "every built-in report opens on a new team", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture(%{team: @every_report})
    conn = log_in_user(conn, user)

    for report <- BuiltIn.all() do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/reports/#{report.slug}")
      # The count, the filter bar's line for a report with a search or filters, the
      # tiles when that line would repeat a tile's count, or nothing to show under tiles
      # that count none.
      assert has_element?(
               lv,
               "#report-count, #report-filters-summary, #report-switch, #report-empty"
             ),
             report.slug

      refute has_element?(lv, "#report-error"), report.slug
    end
  end

  test "Hours by member shows members' hours by kind, for the year picked", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    avery = member_fixture(team, %{name: "Avery Chen"})

    exercise =
      activity_fixture(team, %{activity_kind: "exercise", started_at: ~U[2025-03-01 18:00:00Z]})

    attendance_fixture(exercise, avery, %{
      duration_in_minutes: 150,
      finished_at: DateTime.add(exercise.started_at, 150 * 60)
    })

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/reports/hours-by-member?year=2025")

    assert has_element?(lv, "#report-rows-0", "Avery Chen")
    assert has_element?(lv, "#report-rows-0", "2h 30m")
    assert has_element?(lv, "#report-rows-total", "Total")
    assert has_element?(lv, "#report-filters-summary", "1 member")
    assert has_element?(lv, "#report-csv[href$='/reports/hours-by-member/csv?year=2025']")

    lv |> form("#report-filters", values: %{year: "#{Date.utc_today().year}"}) |> render_change()
    # This year is where Year starts, so the URL leaves it out.
    assert_patch(lv, ~p"/teams/#{team}/reports/hours-by-member")
    assert has_element?(lv, "#report-empty")
  end

  test "How long people stayed charts a career of years, with its rows and CSV", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()

    member_fixture(team, %{joined_at: ~U[2020-01-10 19:00:00Z], left_at: ~U[2021-03-01 19:00:00Z]})

    member_fixture(team, %{joined_at: ~U[1980-01-01 19:00:00Z], left_at: ~U[2020-01-02 19:00:00Z]})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/reports/how-long-people-stayed")

    assert has_element?(lv, ".chart-labels span", "40")
    assert has_element?(lv, "#report-rows-1", "40")
    assert has_element?(lv, "#report-csv")
  end

  test "a chart past its limit draws its first 60 columns, with the rows and CSV", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()

    member_fixture(team, %{joined_at: ~U[2020-01-10 19:00:00Z], left_at: ~U[2020-02-15 19:00:00Z]})

    member_fixture(team, %{joined_at: ~U[2015-01-10 19:00:00Z], left_at: ~U[2020-02-15 19:00:00Z]})

    query = """
    select months_on_team, count(id) from members
    where person = true and standing = 'retired'
    group by months_on_team
    chart columns fill
    """

    {:ok, report} = SaveReport.call(team, user, nil, %{"name" => "Months", "query" => query})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/reports/#{report.id}")

    assert has_element?(lv, "#report-chart .chart-labels span", "60")
    refute has_element?(lv, "#report-chart .chart-labels span", "61")
    assert has_element?(lv, "#report-chart", "The first 60 columns. The table has them all.")
    assert has_element?(lv, "#report-rows-1", "61")
    assert has_element?(lv, "#report-csv")
  end

  test "format name as card links each member to their ID card tab", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture(%{team: %{member_photos_enabled: true}})
    avery = member_fixture(team, %{name: "Avery Chen"})
    member_photo_fixture(avery)

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/reports/members-with-a-photo-waiting")

    card = ~p"/teams/#{team}/members/#{avery.id}/card"
    assert has_element?(lv, ~s|#report-rows-0 a[href="#{card}"]|, "Avery Chen")
  end

  test "Member photos draws a grid, each photo opening the member's ID card tab (#1177)", %{
    conn: conn
  } do
    %{user: user, team: team} = user_with_team_fixture()
    avery = member_fixture(team, %{name: "Avery Chen"})
    riley = member_fixture(team, %{name: "Riley Okafor", has_photo: false})

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/reports/member-photos")

    refute has_element?(lv, "#report-rows")
    card = ~p"/teams/#{team}/members/#{avery.id}/card"
    image = ~p"/teams/#{team}/members/#{avery.id}/image"
    assert has_element?(lv, ~s|#report-photos a[href="#{card}"]|, "Avery Chen")
    assert has_element?(lv, ~s|#report-photos a[href="#{card}"] img[src="#{image}"]|)

    riley_card = ~p"/teams/#{team}/members/#{riley.id}/card"
    assert has_element?(lv, ~s|#report-photos a[href="#{riley_card}"]|, "Riley Okafor")

    assert has_element?(
             lv,
             ~s|#report-photos a[href="#{riley_card}"] .photo-grid-empty|,
             "No photo"
           )

    # A search patches the grid in place: the first tile shows the new member's photo.
    zoe = member_fixture(team, %{name: "Zoe Park"})
    lv |> form("#report-filters", values: %{q: "Zoe"}) |> render_change()
    zoe_image = ~p"/teams/#{team}/members/#{zoe.id}/image"
    assert has_element?(lv, ~s|#report-photos-0 img[src="#{zoe_image}"]|)
  end

  test "a report for fixing rows says where the fix happens", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/reports/activities-with-no-hours-tag")

    assert has_element?(lv, "#report-fix", "Set each one's hours tag in D4H.")
  end

  test "a report that isn't one is not found", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()

    assert_raise Web.Status.NotFound, fn ->
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/reports/nothing")
    end
  end

  describe "a report's page (#784)" do
    @rope """
    select title, started_at
    from activities
    order by started_at desc
    search title
    switch activity 'Kind'
      option incident 'Incidents' where kind = 'incident'
      option exercise 'Exercises' where kind = 'exercise'
    filter when 'When'
      each year(started_at) where year(started_at) = :when
    sort date 'Date' started_at
    page 2
    """

    setup do
      %{user: user, team: team} = user_with_team_fixture()

      for {title, kind, at} <- [
            {"Rope rescue", "exercise", ~U[2026-03-01 18:00:00Z]},
            {"Lost hiker", "incident", ~U[2026-04-01 18:00:00Z]},
            {"Swiftwater", "exercise", ~U[2025-05-01 18:00:00Z]}
          ] do
        activity_fixture(team, %{
          title: title,
          activity_kind: kind,
          started_at: at,
          finished_at: DateTime.add(at, 3600)
        })
      end

      {:ok, report} =
        SaveReport.call(team, user, nil, %{"name" => "Activities by kind", "query" => @rope})

      %{user: user, team: team, report: report}
    end

    test "draws the tiles, the search and filters, sortable headers, and pages", ctx do
      %{conn: conn, user: user, team: team, report: report} = ctx
      path = ~p"/teams/#{team}/reports/#{report.id}"
      {:ok, lv, _html} = conn |> log_in_user(user) |> live(path)

      assert has_element?(lv, "#report-tile-all", "3")
      assert has_element?(lv, "#report-tile-exercise", "2")
      # The All tile says 3, so the line under the bar gives the page's range alone.
      assert has_element?(lv, "#report-filters-summary", "1–2 of 3")
      assert has_element?(lv, "#report-rows-0", "Lost hiker")
      assert has_element?(lv, "nav.pagination", "Page 1 of 2")
      assert has_element?(lv, "th[aria-sort=descending] a[href='#{path}?sort=date']")

      lv |> element("#report-tile-exercise") |> render_click()
      assert_patch(lv, path <> "?activity=exercise")
      assert has_element?(lv, "#report-rows-0", "Rope rescue")

      lv |> form("#report-filters", values: %{when: "2025"}) |> render_change()
      assert_patch(lv, path <> "?activity=exercise&when=2025")
      assert has_element?(lv, "#report-rows-0", "Swiftwater")
      assert has_element?(lv, "#report-csv[href$='/csv?activity=exercise&when=2025']")

      lv |> form("#report-filters", values: %{q: "nothing"}) |> render_change()
      assert has_element?(lv, "#report-empty", "Pick other values above.")
    end

    test "starts on the picks saved with the report, and the URL leaves them out", ctx do
      %{conn: conn, user: user, team: team, report: report} = ctx
      {:ok, report} = SaveReport.call(team, user, report, %{"values" => %{"when" => "2025"}})
      path = ~p"/teams/#{team}/reports/#{report.id}"
      {:ok, lv, _html} = conn |> log_in_user(user) |> live(path)

      assert has_element?(lv, "#report-rows-0", "Swiftwater")
      assert has_element?(lv, "#report-tile-all", "1")

      lv |> form("#report-filters", values: %{when: "all"}) |> render_change()
      assert_patch(lv, path <> "?when=all")
      assert has_element?(lv, "#report-tile-all", "3")
    end

    test "several picks at once show as the switch's menu in the bar", ctx do
      %{conn: conn, user: user, team: team, report: report} = ctx
      path = ~p"/teams/#{team}/reports/#{report.id}"

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(path <> "?activity=incident,exercise")

      refute has_element?(lv, "#report-switch [aria-current]")

      assert has_element?(
               lv,
               "#report-filters select[name='values[activity]'] option[selected]",
               "Incidents or exercises"
             )

      lv |> form("#report-filters", values: %{activity: "incident"}) |> render_change()
      assert_patch(lv, path <> "?activity=incident")
      refute has_element?(lv, "#report-filters select[name='values[activity]']")
    end

    test "Download CSV gives every row the picks keep", ctx do
      %{conn: conn, user: user, team: team, report: report} = ctx

      csv =
        conn
        |> log_in_user(user)
        |> get(~p"/teams/#{team}/reports/#{report.id}/csv?activity=exercise&page=2")
        |> response(200)

      assert csv =~ "Rope rescue"
      assert csv =~ "Swiftwater"
      refute csv =~ "Lost hiker"
    end
  end

  describe "a period (#1137)" do
    @period """
    select title, started_at
    from activities
    where started_at = :when
    order by started_at desc
    filter when 'Period' default '12mo'
    sort date 'Date' started_at
    page 1
    """

    defp days(period),
      do: Service.Period.days(period, DateTime.utc_now(), "America/Vancouver")

    defp dates(period) do
      {first, last} = days(period)
      Service.Period.dates(first, last)
    end

    defp this_year, do: Service.Period.today(DateTime.utc_now(), "America/Vancouver").year

    defp save_period(team, user, query \\ @period, values \\ %{}) do
      {:ok, report} =
        SaveReport.call(team, user, nil, %{
          "name" => "Period",
          "query" => query,
          "values" => values
        })

      ~p"/teams/#{team}/reports/#{report.id}"
    end

    setup do
      %{user: user, team: team} = user_with_team_fixture()
      today = Service.Period.today(DateTime.utc_now(), team.timezone)
      at = DateTime.new!(today, ~T[12:00:00], team.timezone)

      activity_fixture(team, %{
        title: "Today",
        started_at: at,
        finished_at: DateTime.add(at, 3600)
      })

      %{user: user, team: team}
    end

    test "Pick dates freezes the period on screen, and From and To change it", ctx do
      %{conn: conn, user: user, team: team} = ctx
      path = save_period(team, user)
      {:ok, lv, _html} = conn |> log_in_user(user) |> live(path <> "?when=30d")
      thirty = dates("30d")
      {first, last} = days("30d")

      assert has_element?(lv, "#report-filters option[value='#{thirty}']", "Pick dates…")
      refute has_element?(lv, "#report-filters-when-from")

      lv |> form("#report-filters", values: %{when: thirty}) |> render_change()
      assert_patch(lv, path <> "?" <> URI.encode_query(%{"when" => thirty}))
      assert has_element?(lv, "#report-rows-0", "Today")
      assert has_element?(lv, "#report-filters option[selected][value='#{thirty}']", "Pick dates")
      refute has_element?(lv, "#report-filters option", "Pick dates…")
      assert has_element?(lv, "#report-filters-when-from[value='#{first}'][max='#{last}']")
      assert has_element?(lv, "#report-filters-when-to[value='#{last}'][min='#{first}']")

      later = Date.add(first, 1)
      dated = Service.Period.dates(later, last)

      lv
      |> form("#report-filters",
        values: %{when: thirty, _dates: %{when: %{from: Date.to_iso8601(later), to: last}}}
      )
      |> render_change()

      assert_patch(lv, path <> "?" <> URI.encode_query(%{"when" => dated}))

      for box <- [%{from: "", to: last}, %{from: Date.add(last, 1), to: last}] do
        lv
        |> form("#report-filters", values: %{when: dated, _dates: %{when: box}})
        |> render_change()

        assert has_element?(lv, "#report-filters-when-from[value='#{later}']")
        assert has_element?(lv, "#report-csv[href*='#{URI.encode_www_form(dated)}']")
      end

      year = Integer.to_string(this_year())
      lv |> form("#report-filters", values: %{when: year}) |> render_change()
      assert_patch(lv, path <> "?when=#{year}")
      refute has_element?(lv, "#report-filters-when-from")

      lv |> form("#report-filters", values: %{when: "12mo"}) |> render_change()
      assert_patch(lv, path)
    end

    test "the line over the rows names the days it ran over", ctx do
      %{conn: conn, user: user, team: team} = ctx
      path = save_period(team, user)
      {:ok, lv, _html} = conn |> log_in_user(user) |> live(path)
      {first, last} = days("12mo")

      assert has_element?(
               lv,
               "#report-filters-summary",
               "1 activity, #{Service.Format.date_span(first, last)}"
             )

      {:ok, lv, _html} = live(conn |> log_in_user(user), path <> "?when=2025-12-01..2025-12-01")
      assert has_element?(lv, "#report-filters-dates", "Dec 1, 2025")
      refute has_element?(lv, "#report-filters-dates", " to ")

      tiles = """
      select title from activities
      where started_at = :when
      switch activity 'Kind'
        option any 'Any' where title != ''
      filter when 'Period'
      """

      {:ok, lv, _html} =
        live(conn |> log_in_user(user), save_period(team, user, tiles) <> "?activity=any")

      {first, last} = days("#{this_year()}")
      assert has_element?(lv, "#report-filters-summary", Service.Format.date_span(first, last))
      refute has_element?(lv, "#report-filters-summary .table-summary-count")
    end

    test "with no default, it opens with no Clear filters, and this year leaves the link", ctx do
      %{conn: conn, user: user, team: team} = ctx
      path = save_period(team, user, String.replace(@period, " default '12mo'", ""))
      {:ok, lv, _html} = conn |> log_in_user(user) |> live(path)

      refute has_element?(lv, "#report-filters-summary a", "Clear filters")
      lv |> form("#report-filters", values: %{when: "30d"}) |> render_change()
      assert_patch(lv, path <> "?when=30d")
      lv |> form("#report-filters", values: %{when: "#{this_year()}"}) |> render_change()
      assert_patch(lv, path)
    end

    test "12 choices are a select with its lines, 13 the combobox with Pick dates first", ctx do
      %{conn: conn, user: user, team: team} = ctx
      day = Date.new!(this_year() - 7, 6, 1)
      old = DateTime.new!(day, ~T[12:00:00], team.timezone)
      activity_fixture(team, %{started_at: old, finished_at: DateTime.add(old, 3600)})
      path = save_period(team, user)
      {:ok, lv, _html} = conn |> log_in_user(user) |> live(path)

      assert lv
             |> element("#report-filters select[name='values[when]']")
             |> render()
             |> count("<option") == 12

      assert lv
             |> element("#report-filters select[name='values[when]']")
             |> render()
             |> count("<hr") == 2

      day = Date.new!(this_year() - 8, 6, 1)

      older = DateTime.new!(day, ~T[12:00:00], team.timezone)
      activity_fixture(team, %{started_at: older, finished_at: DateTime.add(older, 3600)})
      {:ok, lv, _html} = live(conn |> log_in_user(user), path)

      refute has_element?(lv, "#report-filters select[name='values[when]']:not(.hidden)")
      assert has_element?(lv, "#values_when-combobox[data-keep-pick]:not([data-clearable])")
      assert has_element?(lv, "#values_when-select option:first-child", "Pick dates…")

      refute has_element?(lv, "#values_when-select option", "All")
    end

    test "a pick other than the saved one stays in every link, and Clear returns to it", ctx do
      %{conn: conn, user: user, team: team} = ctx
      path = save_period(team, user, @period, %{"when" => "30d"})
      {:ok, lv, _html} = conn |> log_in_user(user) |> live(path)

      refute has_element?(lv, "#report-filters-summary a", "Clear filters")
      lv |> form("#report-filters", values: %{when: "12mo"}) |> render_change()
      assert_patch(lv, path <> "?when=12mo")

      assert has_element?(lv, "th a[href*='when=12mo'][href*='sort=']")
      assert has_element?(lv, "#report-csv[href$='/csv?when=12mo']")
      assert has_element?(lv, "#report-filters-summary a[href='#{path}']", "Clear filters")
    end

    defp count(html, text), do: length(String.split(html, text)) - 1
  end

  describe "checks (#1241)" do
    setup %{conn: conn} do
      %{user: user, team: team} =
        user_with_team_fixture(%{team: %{checklists_enabled: true}})

      truck = equipment_item_fixture(team, %{title: "Truck 1"})
      member = member_fixture(team, %{name: "Cameron Ruiz"})
      checklist = checklist_fixture(team, %{items: [truck], lines: "Tires\nLights"})

      %{conn: log_in_user(conn, user), user: user, team: team}
      |> Map.merge(%{truck: truck, member: member, checklist: checklist})
    end

    defp save_report(ctx, query) do
      {:ok, report} =
        SaveReport.call(ctx.team, ctx.user, nil, %{"name" => "Mine", "query" => query})

      ~p"/teams/#{ctx.team}/reports/#{report.id}"
    end

    defp check_path(ctx, check),
      do: "/teams/#{ctx.team.subdomain}/equipment/#{ctx.truck.id}/checks/#{check.id}"

    defp checklists_off(team),
      do: team |> Ecto.Changeset.change(checklists_enabled: false) |> App.Repo.update!()

    test "only a team with Checklists has the three reports", %{conn: conn, team: team} do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/reports")
      assert has_element?(lv, "#report-checks-done", "Checks")
      assert has_element?(lv, "#report-check-log", "Check lines")
      assert has_element?(lv, "#report-check-problems", "Problems")

      checklists_off(team)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/reports")

      for slug <- ~w(checks-done check-log check-problems) do
        refute has_element?(lv, "#report-#{slug}")
        assert_error_sent 404, fn -> get(conn, ~p"/teams/#{team}/reports/#{slug}") end
      end
    end

    test "a check's date opens it, and the line over the rows counts checks", ctx do
      %{conn: conn, team: team, truck: truck, checklist: checklist, member: member} = ctx
      check = check_fixture(truck, checklist, member)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/reports/checks-done")
      assert has_element?(lv, "#report-rows a[href='#{check_path(ctx, check)}']")
      assert has_element?(lv, "#report-filters-summary", "1 check")

      second = check_fixture(truck, checklist, member)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/reports/checks-done")
      assert has_element?(lv, "#report-rows a[href='#{check_path(ctx, second)}']")
      assert has_element?(lv, "#report-filters-summary", "2 checks")
    end

    test "a check's date keeps its link in another format, not grouped or with Checklists off",
         ctx do
      %{conn: conn, team: team} = ctx

      check =
        check_fixture(ctx.truck, ctx.checklist, ctx.member, %{at: ~U[2026-12-15 01:12:00.000000Z]})

      link = "#report-rows a[href='#{check_path(ctx, check)}']"

      path =
        save_report(ctx, "select item, checked_at from checks format checked_at as date_time")

      {:ok, lv, _html} = live(conn, path)
      assert has_element?(lv, link, "Dec 14, 2026, 18:12")
      assert has_element?(lv, "#report-count", "1 check")

      grouped = "select checked_at, count(id) from checks group by checked_at"
      {:ok, lv, _html} = live(conn, save_report(ctx, grouped))
      assert has_element?(lv, "#report-rows", "Dec 14, 2026")
      refute has_element?(lv, link)
      assert has_element?(lv, "#report-count", "1 row")

      checklists_off(team)
      {:ok, lv, _html} = live(conn, path)
      assert has_element?(lv, "#report-rows", "Dec 14, 2026, 18:12")
      refute has_element?(lv, link)
    end

    test "a problem opens the check that found it, and a line's date opens nothing", ctx do
      %{conn: conn, team: team, truck: truck, member: member} = ctx
      lines = Enum.map_join(1..5, "\n", &"Line #{&1}")
      checklist = checklist_fixture(team, %{items: [truck], lines: lines})
      answers = Map.new(1..3, &{"Line #{&1}", {:problem, "Broken."}})
      check = check_fixture(truck, checklist, member, %{answers: answers})
      check_fixture(truck, checklist, member)

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/reports/check-problems")
      assert has_element?(lv, "#report-rows a[href='#{check_path(ctx, check)}']")
      assert has_element?(lv, "#report-count", "3 problems")

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/reports/check-log")
      refute has_element?(lv, "#report-rows a[href*='/checks/']")
      assert has_element?(lv, "#report-filters-summary", "10 lines")
    end
  end
end
