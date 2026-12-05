defmodule Web.SafetyReportFormLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Adapter.FileStore
  alias App.Model.SafetyReport
  alias App.Model.SafetyReportFile
  alias App.Repo

  setup do
    %{team: team, member: member, user: user} = member_with_login_fixture()
    team = team |> Ecto.Changeset.change(safety_reports_enabled: true) |> Repo.update!()
    category = safety_report_category_fixture(team, %{title: "Near Miss"})
    severity = safety_report_severity_fixture(team, %{title: "Nil"})

    %{
      conn: log_in_user(build_conn(), user),
      team: team,
      member: member,
      category: category,
      severity: severity
    }
  end

  defp values(ctx, extra) do
    Map.merge(
      %{
        starts_at_local: "2026-10-30T16:20",
        d4h_category_id: ctx.category.d4h_category_id,
        d4h_severity_id: ctx.severity.d4h_severity_id,
        description: "A rock came down the slope.",
        cause: "",
        measures: ""
      },
      extra
    )
  end

  test "a member writes a report from an activity, with a photo or PDF", ctx do
    started = DateTime.utc_now() |> DateTime.add(-2, :day) |> DateTime.truncate(:second)

    activity =
      activity_fixture(ctx.team, %{
        title: "Missing hiker",
        started_at: started,
        address: "Ridge trail, Mount Seymour",
        coordinate: "49.36520,-123.03710"
      })

    old = activity_fixture(ctx.team, %{started_at: DateTime.add(started, -90, :day)})

    {:ok, lv, _html} =
      live(ctx.conn, ~p"/teams/#{ctx.team}/safety-reports/new?activity=#{activity.id}")

    assert has_element?(lv, "h1", "Write a safety report")
    assert has_element?(lv, "#report_activity_id-select option[value='#{activity.id}'][selected]")
    refute has_element?(lv, "#report_activity_id-select option[value='#{old.id}']")
    assert has_element?(lv, "input[name='report[address]'][value='Ridge trail, Mount Seymour']")
    assert has_element?(lv, "input[name='report[coordinate]'][value='49.36520,-123.03710']")

    assert lv |> form("#safety-report-form", report: %{description: ""}) |> render_submit() =~
             "Enter what happened"

    lv
    |> file_input("#safety-report-form", :files, [
      %{name: "slope.pdf", content: "%PDF-1.7 slope", type: "application/pdf"}
    ])
    |> render_upload("slope.pdf")

    {:ok, lv, _html} =
      lv
      |> form("#safety-report-form",
        report: values(ctx, %{activity_id: activity.id, cause: "Rain"})
      )
      |> render_submit()
      |> follow_redirect(ctx.conn)

    assert has_element?(lv, "#flash-info", "Sent your safety report.")
    [report] = SafetyReport |> Repo.all() |> Repo.preload(:files)

    assert %{
             status: :waiting,
             member_id: member_id,
             activity_id: activity_id,
             starts_at: ~U[2026-10-30 23:20:00Z],
             cause: "Rain",
             measures: nil,
             d4h_safety_report_id: nil
           } = report

    assert member_id == ctx.member.id
    assert activity_id == activity.id
    assert [file] = report.files
    assert file.file_name == "slope.pdf"
    assert report |> SafetyReportFile.key(file) |> FileStore.get() == {:ok, "%PDF-1.7 slope"}
    assert has_element?(lv, "#safety-report-#{report.id}", "Waiting")
  end

  test "a member changes their waiting report and takes a file away", ctx do
    report =
      safety_report_fixture(ctx.team, %{
        status: :waiting,
        d4h_safety_report_id: nil,
        member_id: ctx.member.id,
        files_token: FileStore.new_token()
      })

    file =
      Repo.insert!(%SafetyReportFile{
        safety_report_id: report.id,
        file: "old12345.pdf",
        file_name: "old.pdf",
        content_type: "application/pdf",
        file_size: 4
      })

    :ok = report |> SafetyReportFile.key(file) |> FileStore.put("%PDF", "application/pdf")

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/safety-reports/#{report.id}/edit")
    assert has_element?(lv, "#safety-report-file-#{file.id}", "old.pdf")
    lv |> element("#safety-report-file-#{file.id} a") |> render_click()
    refute has_element?(lv, "#safety-report-file-#{file.id}")

    {:ok, _lv, _html} =
      lv
      |> form("#safety-report-form", report: values(ctx, %{description: "Changed."}))
      |> render_submit()
      |> follow_redirect(ctx.conn)

    assert %{description: "Changed."} = Repo.reload!(report)
    assert Repo.all(SafetyReportFile) == []
    assert {:error, :not_found} = report |> SafetyReportFile.key(file) |> FileStore.get()
  end

  test "a team admin's change to an accepted report unapproves, changes, and approves it", _ctx do
    %{user: user, team: team} = user_with_team_fixture()

    team =
      team
      |> Ecto.Changeset.change(safety_reports_enabled: true, d4h_access_key: "team-key")
      |> Repo.update!()

    category = safety_report_category_fixture(team, %{title: "Near Miss"})
    severity = safety_report_severity_fixture(team, %{title: "Nil"})

    report =
      safety_report_fixture(team, %{
        d4h_safety_report_id: 700,
        d4h_category_id: category.d4h_category_id,
        d4h_severity_id: severity.d4h_severity_id,
        starts_at: ~U[2026-10-30 23:20:00Z]
      })

    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      path = String.replace(conn.request_path, ~r{^/v3/team/\d+}, "")
      send(test, {:d4h, conn.method, path, body})
      Req.Test.json(conn, %{"id" => 700})
    end)

    conn = log_in_user(build_conn(), user)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}/edit")
    assert has_element?(lv, ".lead", "Saving changes the report in D4H at once.")
    refute has_element?(lv, "#report_files")

    {:ok, _lv, html} =
      lv
      |> form("#safety-report-form",
        report: %{
          starts_at_local: "2026-10-30T16:20",
          d4h_category_id: category.d4h_category_id,
          d4h_severity_id: severity.d4h_severity_id,
          description: "Now with more detail."
        }
      )
      |> render_submit()
      |> follow_redirect(conn)

    assert html =~ "Saved the safety report."

    assert_received {:d4h, "POST", "/health-safety-reports/700/approval", ~s({"approved":false})}
    assert_received {:d4h, "PATCH", "/health-safety-reports/700", patch}
    assert Jason.decode!(patch) == %{"description" => "Now with more detail."}
    assert_received {:d4h, "POST", "/health-safety-reports/700/approval", ~s({"approved":true})}

    assert %{status: :accepted, description: "Now with more detail."} = Repo.reload!(report)
  end

  # A null location or activity on a D4H report is untried, so neither is taken off there.
  test "a change to a report in D4H can't take its activity or pin away", _ctx do
    %{user: user, team: team} = user_with_team_fixture()

    team =
      team
      |> Ecto.Changeset.change(safety_reports_enabled: true, d4h_access_key: "team-key")
      |> Repo.update!()

    category = safety_report_category_fixture(team, %{title: "Near Miss"})
    severity = safety_report_severity_fixture(team, %{title: "Nil"})
    activity = activity_fixture(team, %{title: "Missing hiker"})

    report =
      safety_report_fixture(team, %{
        d4h_safety_report_id: 700,
        d4h_category_id: category.d4h_category_id,
        d4h_severity_id: severity.d4h_severity_id,
        activity_id: activity.id,
        address: "Ridge trail",
        coordinate: "49.36520,-123.03710"
      })

    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      send(test, :d4h)
      Req.Test.json(conn, %{})
    end)

    conn = log_in_user(build_conn(), user)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}/edit")

    html =
      lv
      |> form("#safety-report-form")
      |> render_submit(%{
        report: %{
          activity_id: "",
          starts_at_local: "2026-10-30T16:20",
          address: "",
          coordinate: "",
          d4h_category_id: category.d4h_category_id,
          d4h_severity_id: severity.d4h_severity_id,
          description: "Slipped on wet rock on the descent."
        }
      })

    assert html =~ "D4H can&#39;t take the activity off a report."
    assert html =~ "D4H can&#39;t take the place off a report."
    refute_received :d4h
    assert %{activity_id: activity_id, coordinate: "49.36520,-123.03710"} = Repo.reload!(report)
    assert activity_id == activity.id
  end

  test "a team admin writes one with member logins off, as their own member (#841 pick 11)",
       ctx do
    %{user: user, team: team} = user_with_team_fixture()
    team = team |> Ecto.Changeset.change(safety_reports_enabled: true) |> Repo.update!()
    me = Repo.get_by!(App.Model.Member, team_id: team.id, email: user.email)

    ctx = %{
      ctx
      | category: safety_report_category_fixture(team),
        severity: safety_report_severity_fixture(team)
    }

    conn = log_in_user(build_conn(), user)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports")
    assert has_element?(lv, "#safety-report-write")
    assert has_element?(lv, "#safety-reports-view-yours")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/new")

    lv
    |> form("#safety-report-form", report: values(ctx, %{}))
    |> render_submit()

    assert [%{member_id: member_id}] = Repo.all(SafetyReport)
    assert member_id == me.id
  end
end
