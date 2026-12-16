defmodule Web.ReportControllerTest do
  use Web.ConnCase

  import App.DataFixtures

  alias App.Operation.SaveReport
  alias App.Report
  alias App.ViewData.ReportRecords
  alias Web.ReportCSV

  test "Download CSV gives the page's rows, unformatted", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team, %{name: "Chen, Avery"})

    exercise =
      activity_fixture(team, %{activity_kind: "exercise", started_at: ~U[2025-03-01 18:00:00Z]})

    incident =
      activity_fixture(team, %{activity_kind: "incident", started_at: ~U[2025-04-01 18:00:00Z]})

    attendance_fixture(exercise, member, %{
      duration_in_minutes: 150,
      finished_at: DateTime.add(exercise.started_at, 150 * 60)
    })

    attendance_fixture(incident, member, %{
      duration_in_minutes: 60,
      finished_at: DateTime.add(incident.started_at, 60 * 60)
    })

    conn =
      conn |> log_in_user(user) |> get(~p"/teams/#{team}/reports/hours-by-member/csv?year=2025")

    assert response_content_type(conn, :csv)

    assert get_resp_header(conn, "content-disposition") == [
             ~s(attachment; filename="#{team.subdomain}-report-hours-by-member.csv")
           ]

    assert response(conn, 200) ==
             "Member,Incident,Exercise,Total\r\n" <>
               "\"Chen, Avery\",1.00,2.50,3.50\r\n" <>
               "Total,1.00,2.50,3.50\r\n"
  end

  test "Milestones' CSV has every milestone the picks keep, past one page (#1187)", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()

    [first | _] =
      for i <- 1..20,
          do: member_fixture(team, %{name: "Member #{i}", joined_at: ~U[2010-01-01 20:00:00Z]})

    search =
      activity_fixture(team, %{
        started_at: ~U[2025-03-01 18:00:00Z],
        finished_at: ~U[2025-03-06 00:00:00Z]
      })

    attendance_fixture(search, first)
    conn = log_in_user(conn, user)

    lines = fn params ->
      conn
      |> get(~p"/teams/#{team}/reports/milestones/csv?#{params}")
      |> response(200)
      |> String.split("\r\n", trim: true)
    end

    # 1, 5, 10, and 15 years each, and 100 hours.
    assert [header | rows] = lines.(when: "all")
    assert header == "Date,Member,Milestone,Activity"
    assert length(rows) == 81

    assert [_header | years] = lines.(kind: "years", when: "all")
    assert length(years) == 80
    assert Enum.all?(years, &(&1 =~ "on the team"))
  end

  test "a period that isn't one runs the filter's default, as the page does (#1137)", %{
    conn: conn
  } do
    %{user: user, team: team} = user_with_team_fixture()
    today = Service.Period.today(DateTime.utc_now(), team.timezone)
    this = today |> Date.beginning_of_month() |> DateTime.new!(~T[12:00:00], team.timezone)
    activity_fixture(team, %{title: "This month", started_at: this, finished_at: this})
    day = Date.new!(today.year - 3, 6, 1)
    old = DateTime.new!(day, ~T[12:00:00], team.timezone)
    activity_fixture(team, %{title: "Years back", started_at: old, finished_at: old})

    query = """
    select title from activities
    where started_at = :when
    filter when 'Period' default '#{today.year - 3}'
    """

    {:ok, report} =
      SaveReport.call(team, user, nil, %{"name" => "Period", "query" => query})

    conn = log_in_user(conn, user)

    for bad <- ["all", "2026-11-30..2025-12-01", "soon"] do
      csv =
        conn |> get(~p"/teams/#{team}/reports/#{report.id}/csv?#{[when: bad]}") |> response(200)

      assert csv == "Activity\r\nYears back\r\n", bad
    end
  end

  test "a place is two columns, Latitude and Longitude, never quoted as a formula" do
    team = team_fixture()
    activity_fixture(team, %{title: "Night search", coordinate: "49.30000,-123.10000"})
    activity_fixture(team, %{title: "No place", coordinate: ""})

    {:ok, result} = Report.run("select title, place from activities order by title", team)
    records = ReportRecords.load(result, team, DateTime.utc_now())

    assert [
             ["Activity", "Latitude", "Longitude"],
             ["Night search", "49.30000", "-123.10000"],
             ["No place", "", ""]
           ] =
             ReportCSV.table(result, records, team)
  end

  test "a photo is a link to it, blank for a member with none (#1177)" do
    team = team_fixture()
    avery = member_fixture(team, %{name: "Avery Chen"})
    member_fixture(team, %{name: "Riley Okafor", has_photo: false})

    {:ok, result} = Report.run("select name, photo from members order by name", team)
    records = ReportRecords.load(result, team, DateTime.utc_now())
    link = Web.Endpoint.url() <> ~p"/teams/#{team}/members/#{avery.id}/image"

    assert [["Member", "Photo"], ["Avery Chen", ^link], ["Riley Okafor", ""]] =
             ReportCSV.table(result, records, team)
  end

  # A header can be a label or a pivot value someone typed, or blank for a plain value.
  test "the header row is safe from formulas and takes a blank label" do
    team = team_fixture()
    activity_fixture(team, %{ref_id: "A1"})

    {:ok, result} =
      App.Report.run("select 'x', ref_id from activities label ref_id '=1+1'", team)

    assert Web.ReportCSV.build(result, %{}, team) == ",'=1+1\r\nx,A1\r\n"
  end

  test "a member who logs in cannot download a report", %{conn: conn} do
    %{user: user, team: team} = member_with_login_fixture()

    assert_raise Web.Status.NotFound, fn ->
      conn |> log_in_user(user) |> get(~p"/teams/#{team}/reports/hours-by-member/csv")
    end
  end

  describe "checks (#1241)" do
    setup %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture(%{team: %{checklists_enabled: true}})
      item = equipment_item_fixture(team, %{title: "Truck 1"})
      checklist = checklist_fixture(team, %{items: [item], lines: "Tires"})
      # 18:12 on December 14 in Vancouver.
      at = ~U[2026-12-15 01:12:00.000000Z]
      check = check_fixture(item, checklist, member_fixture(team), %{at: at})
      %{conn: log_in_user(conn, user), user: user, team: team, check: check, item: item}
    end

    defp csv_lines(ctx, query, params \\ %{}) do
      {:ok, report} =
        SaveReport.call(ctx.team, ctx.user, nil, %{"name" => "Mine", "query" => query})

      get_lines(ctx, report.id, params)
    end

    defp get_lines(ctx, id, params) do
      ctx.conn
      |> get(~p"/teams/#{ctx.team}/reports/#{id}/csv?#{params}")
      |> response(200)
      |> String.split("\r\n", trim: true)
    end

    test "a date and time writes both on the team's clock, and any other date its day", ctx do
      query = "select checked_at from checks"

      assert csv_lines(ctx, query <> " format checked_at as date_time") == [
               "Date",
               "2026-12-14 18:12"
             ]

      assert csv_lines(ctx, query) == ["Date", "2026-12-14"]
      assert csv_lines(ctx, query <> " format checked_at as month") == ["Date", "2026-12-14"]
    end

    test "every row goes in, past the most a page shows, and the query's own limit holds", ctx do
      # The check's own line makes 5,001.
      many_check_lines(ctx.check, 5_000)
      other = equipment_item_fixture(ctx.team, %{title: "Radio 1"})
      checklist = checklist_fixture(ctx.team, %{items: [other], lines: "Battery"})
      check_fixture(other, checklist, member_fixture(ctx.team), %{at: ctx.check.inserted_at})

      params = %{when: "2026", item: ctx.item.id, answer: "ok"}
      assert [_header | lines] = get_lines(ctx, "check-log", params)
      assert length(lines) == 5_001

      assert [_header | ten] = csv_lines(ctx, "select line from check_lines limit 10")
      assert length(ten) == 10
    end
  end
end
