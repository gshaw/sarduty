defmodule Web.SafetyReportLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Adapter.FileStore
  alias App.Model.SafetyReport
  alias App.Model.SafetyReportFile
  alias App.Repo

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    team = team |> Ecto.Changeset.change(safety_reports_enabled: true) |> Repo.update!()
    %{conn: log_in_user(conn, user), user: user, team: team}
  end

  test "shows its facts, its texts as typed, and its fields", %{conn: conn, team: team} do
    category = safety_report_category_fixture(team, %{title: "Near Miss"})
    severity = safety_report_severity_fixture(team, %{title: "Minor"})
    activity = activity_fixture(team, %{title: "Missing hiker", ref_id: "CR-4113"})
    bundle = custom_field_bundle_fixture(team, %{target: "safety_report", title: "EMBC"})
    loose = custom_field_fixture(team, %{target: "safety_report", title: "Position"})

    restricted =
      custom_field_fixture(team, %{
        target: "safety_report",
        title: "Form 7 sent",
        restricted: true,
        bundle_id: bundle.id
      })

    empty = custom_field_fixture(team, %{target: "safety_report", title: "Sent to"})

    archived =
      custom_field_fixture(team, %{
        target: "safety_report",
        title: "Old question",
        archived_at: ~U[2026-01-01 00:00:00Z]
      })

    report =
      safety_report_fixture(team, %{
        starts_at: ~U[2026-10-30 23:20:00Z],
        d4h_category_id: category.d4h_category_id,
        d4h_severity_id: severity.d4h_severity_id,
        activity_id: activity.id,
        address: "Rice Lake Rd, North Vancouver",
        coordinate: "49.3652,-123.0371",
        description: "First line\n<b>second</b>",
        cause: "Wet rock",
        measures: nil,
        custom_values: %{
          to_string(loose.d4h_custom_field_id) => "Team leader",
          to_string(restricted.d4h_custom_field_id) => "Yes",
          to_string(archived.d4h_custom_field_id) => "Hidden"
        }
      })

    {:ok, lv, html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}")

    assert has_element?(lv, "h1", "Near Miss, Oct 30, 2026")
    assert has_element?(lv, "#safety-report-status", "Accepted")
    assert has_element?(lv, "#safety-report-when", "Fri Oct 30, 2026, 16:20")
    assert has_element?(lv, "#safety-report-category", "Near Miss")
    assert has_element?(lv, "#safety-report-severity", "Minor")
    assert has_element?(lv, "#safety-report-activity a", "Missing hiker")
    assert has_element?(lv, "#safety-report-activity", "CR-4113")
    assert has_element?(lv, "#safety-report-where", "Rice Lake Rd, North Vancouver")
    assert has_element?(lv, "#safety-report-maps")

    assert has_element?(lv, "#safety-report-description h2", "What happened")
    assert html =~ "First line\n&lt;b&gt;second&lt;/b&gt;"
    refute has_element?(lv, "#safety-report-description b")
    assert has_element?(lv, "#safety-report-cause", "Wet rock")
    refute has_element?(lv, "#safety-report-measures")

    assert has_element?(lv, "#safety-report-fields h2", "Fields")
    assert has_element?(lv, "#safety-report-fields h2", "EMBC")

    assert has_element?(
             lv,
             "#safety-report-field-values-#{loose.d4h_custom_field_id}",
             "Team leader"
           )

    assert has_element?(
             lv,
             "#safety-report-field-values-#{restricted.d4h_custom_field_id}",
             "Yes"
           )

    refute has_element?(lv, "#safety-report-field-values-#{empty.d4h_custom_field_id}")
    refute has_element?(lv, "#safety-report-field-values-#{archived.d4h_custom_field_id}")
  end

  test "leaves out the facts it has nothing for", %{conn: conn, team: team} do
    category = safety_report_category_fixture(team, %{title: "Near Miss"})

    report =
      safety_report_fixture(team, %{starts_at: nil, d4h_category_id: category.d4h_category_id})

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}")

    assert has_element?(lv, "h1", "Near Miss")
    refute has_element?(lv, "h1", ",")

    for fact <- ~w(when severity activity where) do
      refute has_element?(lv, "#safety-report-#{fact}")
    end

    refute has_element?(lv, "#safety-report-fields")

    gone = safety_report_fixture(team, %{d4h_category_id: 999_999})
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{gone.id}")
    assert has_element?(lv, "h1", "Safety report, Oct 30, 2026")
  end

  defp waiting_fixture(team, member, attrs \\ %{}) do
    report =
      safety_report_fixture(
        team,
        Map.merge(
          %{
            status: :waiting,
            d4h_safety_report_id: nil,
            member_id: member.id,
            files_token: FileStore.new_token(),
            description: "A rock came down the slope."
          },
          attrs
        )
      )

    file = %SafetyReportFile{
      safety_report_id: report.id,
      file: "slope1234.pdf",
      file_name: "slope.pdf",
      content_type: "application/pdf",
      file_size: 9
    }

    :ok = report |> SafetyReportFile.key(file) |> FileStore.put("%PDF-1.7", "application/pdf")
    Repo.insert!(file)
    report
  end

  # D4H writes the report as 700, takes its document, and approves it, or refuses the
  # approval while `refuse` holds true.
  defp stub_d4h(refuse \\ nil) do
    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      path = String.replace(conn.request_path, ~r{^/v3/team/\d+}, "")
      send(test, {:d4h, conn.method, path})

      case {conn.method, path} do
        {"POST", "/health-safety-reports"} ->
          Req.Test.json(conn, %{"id" => 700, "approvedAt" => nil})

        {"POST", "/documents"} ->
          Req.Test.json(conn, %{"id" => 901, "targetResource" => %{"id" => 700}})

        {"POST", "/health-safety-reports/" <> _approval} ->
          approval(conn, refuse && Agent.get(refuse, & &1))

        {"PATCH", "/health-safety-reports/" <> _id} ->
          Req.Test.json(conn, %{"id" => 700, "approvedAt" => nil})
      end
    end)
  end

  defp approval(conn, true = _refuse) do
    conn
    |> Plug.Conn.put_status(409)
    |> Req.Test.json(%{"title" => "Fill in Report compiled by before approving."})
  end

  defp approval(conn, _refuse),
    do: Req.Test.json(conn, %{"id" => 700, "approvedAt" => "1970-01-01T00:00:00Z"})

  defp keyed(team),
    do: team |> Ecto.Changeset.change(d4h_access_key: "team-key") |> Repo.update!()

  test "a team admin accepts a waiting report: written, its photo attached, and approved",
       %{conn: conn, team: team} do
    team = keyed(team)
    cameron = member_fixture(team, %{name: "Cameron Ruiz"})
    report = waiting_fixture(team, cameron)
    [file] = Repo.preload(report, :files).files
    stub_d4h()

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}")
    assert has_element?(lv, "#safety-report-status", "Waiting")
    assert has_element?(lv, "#safety-report-member", "Cameron Ruiz")
    assert has_element?(lv, "#safety-report-photo-#{file.id}", "slope.pdf")
    assert has_element?(lv, "#safety-report-decline")
    assert has_element?(lv, "#safety-report-delete")

    path = ~p"/teams/#{team}/safety-reports/#{report.id}/files/#{file.id}"
    assert response(get(conn, path), 200) == "%PDF-1.7"

    lv |> form("#accept-form") |> render_submit()

    assert_received {:d4h, "POST", "/health-safety-reports"}
    assert_received {:d4h, "POST", "/documents"}
    assert_received {:d4h, "POST", "/health-safety-reports/700/approval"}

    assert %{status: :accepted, d4h_safety_report_id: 700, decided_at: %DateTime{}} =
             Repo.reload!(report)

    assert Repo.all(SafetyReportFile) == []
    assert {:error, :not_found} = report |> SafetyReportFile.key(file) |> FileStore.get()
    assert has_element?(lv, "#safety-report-status", "Accepted")
    refute has_element?(lv, "#safety-report-accept")
    refute has_element?(lv, "#safety-report-delete")
    assert has_element?(lv, "#safety-report-change")
  end

  test "an approval D4H refuses waits, and Send again sends only that", %{conn: conn, team: team} do
    team = keyed(team)
    report = waiting_fixture(team, member_fixture(team))
    {:ok, refuse} = Agent.start_link(fn -> true end)
    stub_d4h(refuse)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}")
    html = lv |> form("#accept-form") |> render_submit()
    assert html =~ "Fill in Report compiled by before approving."
    assert_received {:d4h, "POST", "/documents"}

    assert %{status: :waiting, d4h_safety_report_id: 700} = Repo.reload!(report)
    assert has_element?(lv, "#safety-report-steps-left", "Not all of it reached D4H")
    refute has_element?(lv, "#safety-report-accept")
    refute has_element?(lv, "#safety-report-decline")
    assert [%{d4h_document_id: 901}] = Repo.all(SafetyReportFile)

    Agent.update(refuse, fn _refuse -> false end)
    lv |> form("#safety-report-send-again") |> render_submit()

    refute_received {:d4h, "POST", "/documents"}
    assert %{status: :accepted} = Repo.reload!(report)
    refute has_element?(lv, "#safety-report-steps-left")
  end

  # A file the store lost can't come back, so the accept pauses before approving until
  # the team admin says to go on without it.
  test "a file the store lost pauses the accept until the admin goes on without it",
       %{conn: conn, team: team} do
    team = keyed(team)
    report = waiting_fixture(team, member_fixture(team))
    [file] = Repo.preload(report, :files).files
    :ok = report |> SafetyReportFile.key(file) |> FileStore.delete()
    stub_d4h()

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}")
    lv |> form("#accept-form") |> render_submit()

    assert_received {:d4h, "POST", "/health-safety-reports"}
    refute_received {:d4h, "POST", "/documents"}
    refute_received {:d4h, "POST", "/health-safety-reports/700/approval"}
    assert %{status: :waiting} = Repo.reload!(report)
    assert has_element?(lv, "#safety-report-steps-left", "SAR Duty did not keep slope.pdf")
    refute has_element?(lv, "#safety-report-send-again")

    lv |> form("#safety-report-send-without") |> render_submit()

    refute_received {:d4h, "POST", "/health-safety-reports"}
    assert_received {:d4h, "POST", "/health-safety-reports/700/approval"}
    assert %{status: :accepted} = Repo.reload!(report)
    assert has_element?(lv, "#safety-report-lost-files", "slope.pdf")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}")
    assert has_element?(lv, "#safety-report-lost-files", "slope.pdf")
  end

  test "a create D4H refuses sends nothing after it", %{conn: conn, team: team} do
    team = keyed(team)
    report = waiting_fixture(team, member_fixture(team))
    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      send(test, {:d4h, conn.method, conn.request_path})

      conn
      |> Plug.Conn.put_status(400)
      |> Req.Test.json(%{"title" => "Category is not valid."})
    end)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}")
    assert lv |> form("#accept-form") |> render_submit() =~ "Category is not valid."

    assert_received {:d4h, "POST", _create}
    refute_received {:d4h, _method, _path}
    assert %{status: :waiting, d4h_safety_report_id: nil} = Repo.reload!(report)
    refute has_element?(lv, "#safety-report-steps-left")
    assert has_element?(lv, "#safety-report-accept")

    [set] = App.Model.ChangeSet |> Repo.all() |> Repo.preload(:rows)
    [_create | rest] = Enum.sort_by(set.rows, & &1.id)

    assert Enum.map(rest, &{&1.status, &1.error}) ==
             List.duplicate(
               {:failed, "A step before this one did not go, so this was not sent."},
               2
             )
  end

  test "a team admin declines one with a reason the member sees", %{conn: conn, team: team} do
    report = waiting_fixture(team, member_fixture(team, %{name: "Cameron Ruiz"}))
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}")

    assert lv |> form("#decline-form", decline: %{reason: ""}) |> render_submit() =~
             "Enter why, for the member"

    {:ok, _lv, html} =
      lv
      |> form("#decline-form", decline: %{reason: "Jordan sent one on the same ice."})
      |> render_submit()
      |> follow_redirect(conn)

    assert html =~ "Declined the safety report."

    assert %{status: :declined, decline_reason: "Jordan sent one on the same ice."} =
             Repo.reload!(report)

    assert Repo.all(SafetyReportFile) == []
  end

  test "one written in D4H and not approved can be accepted, never declined or deleted",
       %{conn: conn, team: team} do
    report = safety_report_fixture(team, %{status: :waiting})
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}")

    assert has_element?(lv, "#safety-report-accept", "Accepting approves the report in D4H.")
    refute has_element?(lv, "#safety-report-decline")
    refute has_element?(lv, "#safety-report-delete")
    assert has_element?(lv, "#safety-report-change")
  end

  test "a team admin's own report takes a box to accept (#697)",
       %{conn: conn, team: team, user: user} do
    team = team |> keyed() |> Ecto.Changeset.change(member_logins: true) |> Repo.update!()
    me = Repo.get_by!(App.Model.Member, team_id: team.id, email: user.email)
    mine = waiting_fixture(team, me)
    stub_d4h()

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{mine.id}")
    assert has_element?(lv, "#accept-own")
    assert has_element?(lv, "#safety-report-accept-button[disabled]")

    assert render_submit(lv, "accept", %{}) =~ "Select Accept my own report to accept yours."
    assert Repo.reload!(mine).status == :waiting

    lv |> form("#accept-form", own: "true") |> render_submit()
    assert Repo.reload!(mine).status == :accepted
  end

  test "a member opens only their own" do
    %{team: team, member: member, user: user} = member_with_login_fixture()
    team = team |> Ecto.Changeset.change(safety_reports_enabled: true) |> Repo.update!()
    conn = log_in_user(build_conn(), user)

    secret =
      custom_field_fixture(team, %{
        target: "safety_report",
        title: "Form 7 sent",
        restricted: true
      })

    open = custom_field_fixture(team, %{target: "safety_report", title: "Position"})

    values = %{
      to_string(secret.d4h_custom_field_id) => "Yes",
      to_string(open.d4h_custom_field_id) => "Lead"
    }

    mine = waiting_fixture(team, member, %{custom_values: values})
    theirs = waiting_fixture(team, member_fixture(team))

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{mine.id}")
    refute has_element?(lv, "#safety-report-accept")
    refute has_element?(lv, "#safety-report-decline")
    assert has_element?(lv, "#safety-report-change")
    assert has_element?(lv, "#safety-report-field-values", "Position")
    refute has_element?(lv, "#safety-report-field-values", "Form 7 sent")

    {:ok, _lv, html} =
      lv |> element("#safety-report-delete") |> render_click() |> follow_redirect(conn)

    assert html =~ "Deleted the safety report."
    refute Repo.get(SafetyReport, mine.id)

    for path <- [
          ~p"/teams/#{team}/safety-reports/#{theirs.id}",
          ~p"/teams/#{team}/safety-reports/#{theirs.id}/edit"
        ] do
      assert_error_sent 404, fn -> get(conn, path) end
    end
  end
end
