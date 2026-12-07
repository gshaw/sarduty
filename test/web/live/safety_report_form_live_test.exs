defmodule Web.SafetyReportFormLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Adapter.D4H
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

    assert has_element?(lv, "#flash-info", "Safety report sent.")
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

  test "picking an activity fills an empty When and Where, only on a new report", ctx do
    started = DateTime.utc_now() |> DateTime.add(-2, :day) |> DateTime.truncate(:second)

    activity =
      activity_fixture(ctx.team, %{
        started_at: started,
        address: "Ridge trail, Mount Seymour",
        coordinate: "49.36520,-123.03710"
      })

    pick = %{
      "_target" => ["report", "activity_id"],
      "report" => %{
        "activity_id" => to_string(activity.id),
        "starts_at_local" => "",
        "address" => "",
        "coordinate" => ""
      }
    }

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/safety-reports/new")
    render_change(lv, "validate", pick)
    assert has_element?(lv, "input[name='report[address]'][value='Ridge trail, Mount Seymour']")
    assert has_element?(lv, "input[name='report[starts_at_local]'][value^='20']")

    report =
      safety_report_fixture(ctx.team, %{
        status: :waiting,
        d4h_safety_report_id: nil,
        member_id: ctx.member.id
      })

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/safety-reports/#{report.id}/edit")
    render_change(lv, "validate", pick)
    refute has_element?(lv, "input[name='report[address]'][value='Ridge trail, Mount Seymour']")
  end

  test "an activity older than 60 days fills in when opened from its page", ctx do
    old = activity_fixture(ctx.team, %{started_at: DateTime.add(DateTime.utc_now(), -90, :day)})
    other = activity_fixture(ctx.team, %{started_at: DateTime.add(DateTime.utc_now(), -80, :day)})

    {:ok, lv, _html} =
      live(ctx.conn, ~p"/teams/#{ctx.team}/safety-reports/new?activity=#{old.id}")

    assert has_element?(lv, "#report_activity_id-select option[value='#{old.id}'][selected]")
    refute has_element?(lv, "#report_activity_id-select option[value='#{other.id}']")
  end

  test "asks the fields set to The person reporting, and keeps the answers", ctx do
    position =
      custom_field_fixture(ctx.team, %{
        target: "safety_report",
        title: "Position of person who compiled the report",
        field_type: "multiple_choice",
        required: true,
        filled_by: :reporter,
        options: [
          %{"id" => 11, "label" => "Team Leader", "ordering" => 0, "archived" => false},
          %{"id" => 12, "label" => "Safety Officer", "ordering" => 1, "archived" => false}
        ]
      })

    note =
      custom_field_fixture(ctx.team, %{
        target: "safety_report",
        title: "Note",
        filled_by: :reporter
      })

    form7 =
      custom_field_fixture(ctx.team, %{target: "safety_report", title: "Form 7", required: true})

    custom_field_fixture(ctx.team, %{
      target: "safety_report",
      title: "Report compiled by",
      filled_by: :reporter_name
    })

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/safety-reports/new")

    assert has_element?(lv, "#custom-field-#{position.d4h_custom_field_id}", "Needed to accept")
    assert has_element?(lv, "#custom-field-#{note.d4h_custom_field_id}")
    refute has_element?(lv, "#custom-field-#{form7.d4h_custom_field_id}")

    assert has_element?(
             lv,
             "#safety-report-filled",
             "SAR Duty adds your name from your member details."
           )

    {:ok, _lv, _html} =
      lv
      |> form("#safety-report-form",
        report: values(ctx, %{}),
        fields: %{
          "#{position.d4h_custom_field_id}" => ["12"],
          "#{note.d4h_custom_field_id}" => " Was on belay "
        }
      )
      |> render_submit()
      |> follow_redirect(ctx.conn)

    [report] = Repo.all(SafetyReport)

    assert report.custom_values == %{
             "#{position.d4h_custom_field_id}" => [12],
             "#{note.d4h_custom_field_id}" => "Was on belay"
           }

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/safety-reports/#{report.id}/edit")
    assert has_element?(lv, "#custom-field-#{position.d4h_custom_field_id}-12[checked]")

    lv
    |> form("#safety-report-form",
      report: values(ctx, %{}),
      fields: %{"#{note.d4h_custom_field_id}" => ""}
    )
    |> render_submit()

    assert Repo.reload!(report).custom_values == %{"#{position.d4h_custom_field_id}" => [12]}
  end

  test "an answer to a field made restricted after the form opened isn't saved", ctx do
    note =
      custom_field_fixture(ctx.team, %{
        target: "safety_report",
        title: "Note",
        filled_by: :reporter
      })

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/safety-reports/new")
    assert has_element?(lv, "#custom-field-#{note.d4h_custom_field_id}")

    note |> Ecto.Changeset.change(restricted: true) |> Repo.update!()

    {:ok, _lv, _html} =
      lv
      |> form("#safety-report-form",
        report: values(ctx, %{}),
        fields: %{"#{note.d4h_custom_field_id}" => "Was on belay"}
      )
      |> render_submit()
      |> follow_redirect(ctx.conn)

    assert [%{custom_values: values}] = Repo.all(SafetyReport)
    assert values in [nil, %{}]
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

    assert html =~ "Safety report saved."

    assert_received {:d4h, "POST", "/health-safety-reports/700/approval", ~s({"approved":false})}
    assert_received {:d4h, "PATCH", "/health-safety-reports/700", patch}
    assert Jason.decode!(patch) == %{"description" => "Now with more detail."}
    assert_received {:d4h, "POST", "/health-safety-reports/700/approval", ~s({"approved":true})}

    assert %{status: :accepted, description: "Now with more detail."} = Repo.reload!(report)
  end

  test "Change report won't clear an answer D4H needs on an accepted report", _ctx do
    %{user: user, team: team} = user_with_team_fixture()

    team =
      team
      |> Ecto.Changeset.change(safety_reports_enabled: true, d4h_access_key: "team-key")
      |> Repo.update!()

    category = safety_report_category_fixture(team, %{title: "Near Miss"})
    severity = safety_report_severity_fixture(team, %{title: "Nil"})

    form7 =
      custom_field_fixture(team, %{target: "safety_report", title: "Form 7", required: true})

    # Made mandatory in D4H after the report was accepted.
    compiled =
      custom_field_fixture(team, %{
        target: "safety_report",
        title: "Compiled by",
        required: true,
        filled_by: :reporter_name
      })

    report =
      safety_report_fixture(team, %{
        d4h_safety_report_id: 700,
        d4h_category_id: category.d4h_category_id,
        d4h_severity_id: severity.d4h_severity_id,
        description: "What happened.",
        custom_values: %{"#{form7.d4h_custom_field_id}" => "Yes"}
      })

    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      send(test, {:d4h, conn.method})
      Req.Test.json(conn, %{"id" => 700})
    end)

    conn = log_in_user(build_conn(), user)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}/edit")

    html =
      lv
      |> form("#safety-report-form",
        report: %{description: "What happened."},
        fields: %{"#{form7.d4h_custom_field_id}" => ""}
      )
      |> render_submit()

    id = form7.d4h_custom_field_id
    assert html =~ "Answer the field needed to accept: Form 7."

    assert has_element?(
             lv,
             "#report-errors a[href='#custom-field-#{id}']",
             "Answer the field needed to accept: Form 7."
           )

    assert has_element?(
             lv,
             "#safety-report-questions .field-missing",
             "Answer the field needed to accept: Form 7."
           )

    assert has_element?(lv, "#safety-report-questions .field-missing", "Missing")

    assert has_element?(
             lv,
             "#report-errors a[href='#custom-field-#{compiled.d4h_custom_field_id}']",
             "Answer the field needed to accept: Compiled by."
           )

    refute has_element?(lv, "#report_custom_values")
    refute_received {:d4h, _method}
    assert Repo.reload!(report).custom_values == %{"#{form7.d4h_custom_field_id}" => "Yes"}
  end

  test "Change report asks for a needed SAR Duty answer an accepted report lacks", _ctx do
    %{user: user, team: team} = user_with_team_fixture()

    team =
      team
      |> Ecto.Changeset.change(safety_reports_enabled: true, d4h_access_key: "team-key")
      |> Repo.update!()

    category = safety_report_category_fixture(team, %{title: "Near Miss"})
    severity = safety_report_severity_fixture(team, %{title: "Nil"})

    compiled =
      custom_field_fixture(team, %{
        target: "safety_report",
        title: "Report compiled by",
        required: true,
        filled_by: :reporter_name
      })

    phone =
      custom_field_fixture(team, %{
        target: "safety_report",
        title: "Phone",
        required: true,
        filled_by: :reporter_phone
      })

    report =
      safety_report_fixture(team, %{
        d4h_safety_report_id: 700,
        d4h_category_id: category.d4h_category_id,
        d4h_severity_id: severity.d4h_severity_id,
        starts_at: ~U[2026-10-30 23:20:00Z],
        description: "What happened.",
        custom_values: %{"#{phone.d4h_custom_field_id}" => "604-555-0100"}
      })

    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:d4h, conn.method, body})
      Req.Test.json(conn, %{"id" => 700})
    end)

    conn = log_in_user(build_conn(), user)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}/edit")
    assert has_element?(lv, "#custom-field-#{compiled.d4h_custom_field_id}")
    refute has_element?(lv, "#custom-field-#{phone.d4h_custom_field_id}")

    lv
    |> form("#safety-report-form",
      report: %{description: "Now with more detail."},
      fields: %{"#{compiled.d4h_custom_field_id}" => "Sam Ortiz"}
    )
    |> render_submit()

    assert_received {:d4h, "POST", ~s({"approved":false})}
    assert_received {:d4h, "PATCH", _patch}
    assert_received {:d4h, "POST", ~s({"approved":true})}

    assert %{status: :accepted, custom_values: values} = Repo.reload!(report)

    assert values == %{
             "#{compiled.d4h_custom_field_id}" => "Sam Ortiz",
             "#{phone.d4h_custom_field_id}" => "604-555-0100"
           }
  end

  test "a team admin's own new report asks only the reporter's fields", _ctx do
    %{user: user, team: team} = user_with_team_fixture()
    team = team |> Ecto.Changeset.change(safety_reports_enabled: true) |> Repo.update!()
    form7 = custom_field_fixture(team, %{target: "safety_report", title: "Form 7"})

    note =
      custom_field_fixture(team, %{target: "safety_report", title: "Note", filled_by: :reporter})

    {:ok, lv, _html} =
      live(log_in_user(build_conn(), user), ~p"/teams/#{team}/safety-reports/new")

    assert has_element?(lv, "#custom-field-#{note.d4h_custom_field_id}")
    refute has_element?(lv, "#custom-field-#{form7.d4h_custom_field_id}")
  end

  test "a team admin changes an accepted report's answers, and only those go", _ctx do
    %{user: user, team: team} = user_with_team_fixture()

    team =
      team
      |> Ecto.Changeset.change(safety_reports_enabled: true, d4h_access_key: "team-key")
      |> Repo.update!()

    category = safety_report_category_fixture(team, %{title: "Near Miss"})
    severity = safety_report_severity_fixture(team, %{title: "Nil"})
    action = custom_field_fixture(team, %{target: "safety_report", title: "Action"})
    kept = custom_field_fixture(team, %{target: "safety_report", title: "Kept"})

    report =
      safety_report_fixture(team, %{
        d4h_safety_report_id: 700,
        d4h_category_id: category.d4h_category_id,
        d4h_severity_id: severity.d4h_severity_id,
        starts_at: ~U[2026-10-30 23:20:00Z],
        description: "What happened.",
        custom_values: %{
          "#{action.d4h_custom_field_id}" => "None",
          "#{kept.d4h_custom_field_id}" => "Same"
        }
      })

    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:d4h, conn.method, body})
      Req.Test.json(conn, %{"id" => 700})
    end)

    conn = log_in_user(build_conn(), user)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}/edit")

    lv
    |> form("#safety-report-form",
      report: %{description: "What happened."},
      fields: %{"#{action.d4h_custom_field_id}" => "New rope"}
    )
    |> render_submit()

    assert_received {:d4h, "POST", ~s({"approved":false})}
    assert_received {:d4h, "PATCH", patch}

    assert Jason.decode!(patch) == %{
             "customFieldValues" => [%{"id" => action.d4h_custom_field_id, "value" => "New rope"}]
           }

    assert Repo.reload!(report).custom_values == %{
             "#{action.d4h_custom_field_id}" => "New rope",
             "#{kept.d4h_custom_field_id}" => "Same"
           }
  end

  # D4H refuses a null location or activity on a report (#1160).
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

  test "a change on a Records team takes the pin away, never the activity (#1160)", _ctx do
    %{user: user, team: team} = user_with_team_fixture()

    team =
      team
      |> Ecto.Changeset.change(
        safety_reports_enabled: true,
        d4h_access_key: "team-key",
        d4h_api_host: D4H.records_host()
      )
      |> Repo.update!()

    category = safety_report_category_fixture(team, %{title: "Near Miss"})
    severity = safety_report_severity_fixture(team, %{title: "Nil"})
    activity = activity_fixture(team, %{title: "Missing hiker"})

    report =
      safety_report_fixture(team, %{
        d4h_safety_report_id: 700,
        d4h_category_id: category.d4h_category_id,
        d4h_severity_id: severity.d4h_severity_id,
        starts_at: ~U[2026-10-30 23:20:00Z],
        description: "Slipped on wet rock on the descent.",
        activity_id: activity.id,
        address: "Ridge trail",
        coordinate: "49.36520,-123.03710"
      })

    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:d4h, conn.method, body})
      Req.Test.json(conn, %{"id" => 700})
    end)

    conn = log_in_user(build_conn(), user)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}/edit")

    submit = fn activity_id ->
      lv
      |> form("#safety-report-form")
      |> render_submit(%{
        report: %{
          activity_id: activity_id,
          starts_at_local: "2026-10-30T16:20",
          address: "",
          coordinate: "",
          d4h_category_id: category.d4h_category_id,
          d4h_severity_id: severity.d4h_severity_id,
          description: "Slipped on wet rock on the descent."
        }
      })
    end

    assert submit.("") =~ "SAR Duty Records can&#39;t take the activity off a report."
    refute_received {:d4h, _method, _body}

    submit.(activity.id)
    assert_received {:d4h, "PATCH", patch}
    assert %{"location" => nil, "address" => %{"street" => ""}} = Jason.decode!(patch)
    assert %{coordinate: nil, address: nil} = Repo.reload!(report)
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
