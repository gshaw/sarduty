defmodule Web.SafetyReportLiveTest do
  use Web.ConnCase
  use Oban.Testing, repo: App.Repo, engine: Oban.Engines.Lite

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Adapter.FileStore
  alias App.Model.SafetyReport
  alias App.Model.SafetyReportFile
  alias App.Operation.SendSafetyReport
  alias App.Repo
  alias App.Worker.DeleteFilesWorker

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

        {"GET", "/documents/901/download"} ->
          conn
          |> Plug.Conn.put_resp_content_type("application/pdf")
          |> Plug.Conn.send_resp(200, "%PDF-1.7 from D4H")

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

  test "accepting queues the files' delete with the accept, and leaves the file till it runs",
       %{team: team, user: user} do
    team = keyed(team)
    report = waiting_fixture(team, member_fixture(team, %{name: "Cameron Ruiz"}))
    [file] = Repo.preload(report, :files).files
    key = SafetyReportFile.key(report, file)
    stub_d4h()

    Oban.Testing.with_testing_mode(:manual, fn ->
      assert {:ok, %{status: :accepted}} =
               SendSafetyReport.accept(team, report, user, DateTime.utc_now(), member: nil)

      assert_enqueued(worker: DeleteFilesWorker, args: %{keys: [key]})
    end)

    assert Repo.all(SafetyReportFile) == []
    assert {:ok, "%PDF-1.7"} = FileStore.get(key)
    assert :ok = perform_job(DeleteFilesWorker, %{keys: [key]})
    assert {:error, :not_found} = FileStore.get(key)
  end

  test "a team admin accepts a waiting report: written, its photo attached, and approved",
       %{conn: conn, team: team, user: user} do
    team = keyed(team)
    cameron = member_fixture(team, %{name: "Cameron Ruiz"})
    report = waiting_fixture(team, cameron)
    [file] = Repo.preload(report, :files).files
    stub_d4h()

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}")
    assert has_element?(lv, "#safety-report-status", "Waiting")
    assert has_element?(lv, "#safety-report-member", "Cameron Ruiz")
    assert has_element?(lv, "#safety-report-photo-#{file.id} a.link", "slope.pdf")
    assert has_element?(lv, "#safety-report-decline")
    assert has_element?(lv, "#safety-report-delete")

    path = ~p"/teams/#{team}/safety-reports/#{report.id}/files/#{file.id}"
    assert response(get(conn, path), 200) == "%PDF-1.7"

    {:ok, list, _html} =
      lv |> form("#accept-form") |> render_submit() |> follow_redirect(conn)

    assert has_element?(list, "#flash-info", "Safety report accepted.")
    assert has_element?(list, "#safety-reports-view-waiting[aria-current]")

    assert_received {:d4h, "POST", "/health-safety-reports"}
    assert_received {:d4h, "POST", "/documents"}
    assert_received {:d4h, "POST", "/health-safety-reports/700/approval"}

    assert %{status: :accepted, d4h_safety_report_id: 700, decided_at: %DateTime{}} =
             Repo.reload!(report)

    assert Repo.all(SafetyReportFile) == []
    assert {:error, :not_found} = report |> SafetyReportFile.key(file) |> FileStore.get()
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}")
    me = Repo.get_by!(App.Model.Member, team_id: team.id, email: user.email)
    assert has_element?(lv, "#safety-report-status", me.name)
    refute has_element?(lv, "#safety-report-status", user.email)
    refute has_element?(lv, "#safety-report-accept")
    refute has_element?(lv, "#safety-report-delete")
    assert has_element?(lv, "#safety-report-change")

    assert %{documents: [%{"d4h_document_id" => 901, "title" => "slope.pdf"}]} =
             Repo.reload!(report)

    assert has_element?(lv, "#safety-report-document-901 a.link", "slope.pdf")
    refute has_element?(lv, "#safety-report-photo-#{file.id}")

    response = get(conn, ~p"/teams/#{team}/safety-reports/#{report.id}/documents/901")
    assert response(response, 200) == "%PDF-1.7 from D4H"
    assert get_resp_header(response, "content-disposition") == [~s(inline; filename="slope.pdf")]
    assert get_resp_header(response, "cache-control") == ["private, no-store"]
  end

  test "an approval D4H refuses waits, and Send again sends only that",
       %{conn: conn, team: team, user: user} do
    team = keyed(team)
    witnesses = custom_field_fixture(team, %{title: "Witnesses", target: "safety_report"})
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

    # Saving answers now would discard the steps left.
    pending = Repo.reload!(report)
    answers = %{Integer.to_string(witnesses.d4h_custom_field_id) => "Sam Ortiz"}

    assert SendSafetyReport.save_answers(team, pending, answers, user, DateTime.utc_now()) ==
             {:error, :decided}

    assert %{change_set_id: change_set_id, custom_values: values} = Repo.reload!(report)
    assert change_set_id == pending.change_set_id and change_set_id != nil
    refute Map.has_key?(values || %{}, Integer.to_string(witnesses.d4h_custom_field_id))

    Agent.update(refuse, fn _refuse -> false end)
    lv |> form("#safety-report-send-again") |> render_submit()

    refute_received {:d4h, "POST", "/documents"}
    assert %{status: :accepted, decided_by_user_id: decided_by} = Repo.reload!(report)
    assert decided_by == user.id
    refute has_element?(lv, "#safety-report-steps-left")
  end

  test "another team admin's Send again leaves who accepted it as the first",
       %{conn: conn, team: team, user: user} do
    team = keyed(team)
    report = waiting_fixture(team, member_fixture(team))
    {:ok, refuse} = Agent.start_link(fn -> true end)
    stub_d4h(refuse)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}")
    lv |> form("#accept-form") |> render_submit()
    Agent.update(refuse, fn _refuse -> false end)

    other = App.AccountsFixtures.user_fixture()
    {:ok, _report} = SendSafetyReport.send_again(team, report, other, DateTime.utc_now())

    assert %{status: :accepted, decided_by_user_id: decided_by} = Repo.reload!(report)
    assert decided_by == user.id
  end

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

    {:ok, _list, _html} =
      lv |> form("#safety-report-send-without") |> render_submit() |> follow_redirect(conn)

    refute_received {:d4h, "POST", "/health-safety-reports"}
    assert_received {:d4h, "POST", "/health-safety-reports/700/approval"}
    assert %{status: :accepted} = Repo.reload!(report)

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
             "Enter a reason"

    {:ok, _lv, html} =
      lv
      |> form("#decline-form", decline: %{reason: "Jordan sent one on the same ice."})
      |> render_submit()
      |> follow_redirect(conn)

    assert html =~ "Safety report declined."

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

  test "a team admin answers their fields, SAR Duty fills in who, and Accept waits for D4H's",
       %{conn: conn, team: team, user: user} do
    team = keyed(team)

    App.Model.Member
    |> Repo.get_by!(team_id: team.id, email: user.email)
    |> Ecto.Changeset.change(name: "Alex Chen", phone: "604-555-0112")
    |> Repo.update!()

    cameron =
      member_fixture(team, %{
        name: "Cameron Ruiz",
        phone: "604-555-0101",
        email: "cameron@example.com"
      })

    report_field = fn attrs ->
      custom_field_fixture(team, Map.put(attrs, :target, "safety_report"))
    end

    position = report_field.(%{title: "Position", filled_by: :reporter})

    form7 =
      report_field.(%{
        title: "Was a WorkSafe BC form 7 completed?",
        field_type: "single_choice",
        required: true,
        options: [
          %{"id" => 1, "label" => "YES", "ordering" => 0, "archived" => false},
          %{"id" => 2, "label" => "NO", "ordering" => 1, "archived" => false}
        ]
      })

    compiled =
      report_field.(%{title: "Report compiled by", required: true, filled_by: :reporter_name})

    approved = report_field.(%{title: "Report approved by", filled_by: :accepter_name})
    hint = report_field.(%{title: "Type of incident", filled_by: :nobody})
    id = &Integer.to_string(&1.d4h_custom_field_id)

    report =
      waiting_fixture(team, cameron, %{custom_values: %{id.(position) => "Team Leader"}})

    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      path = String.replace(conn.request_path, ~r{^/v3/team/\d+}, "")
      send(test, {:d4h, conn.method, path, body})

      case path do
        "/documents" -> Req.Test.json(conn, %{"id" => 901, "targetResource" => %{"id" => 700}})
        _report -> Req.Test.json(conn, %{"id" => 700, "approvedAt" => nil})
      end
    end)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}")

    assert has_element?(lv, "#safety-report-field-values-#{id.(position)}", "Team Leader")
    refute has_element?(lv, "#safety-report-field-values-#{id.(form7)}")
    refute has_element?(lv, "#safety-report-field-values-#{id.(hint)}")
    assert has_element?(lv, "#safety-report-questions #custom-field-#{id.(form7)}")
    assert has_element?(lv, "#safety-report-questions .field-missing", "Missing")
    assert has_element?(lv, "#safety-report-missing", "1 of 2 answers needed to accept is empty.")
    assert has_element?(lv, "#safety-report-filled-#{id.(compiled)}", "Cameron Ruiz")
    assert has_element?(lv, "#safety-report-filled-#{id.(approved)}", "Alex Chen")
    assert has_element?(lv, "#safety-report-accept-button[disabled]")

    assert render_submit(lv, "accept", %{}) =~
             "Answer the field needed to accept: Was a WorkSafe BC form 7 completed?"

    lv
    |> form("#accept-form", fields: %{id.(form7) => "2"})
    |> render_submit(%{"do" => "save"})

    refute_received {:d4h, _method, _path, _body}
    assert Repo.reload!(report).custom_values[id.(form7)] == [2]
    assert has_element?(lv, "#flash-info", "Answers saved.")
    refute has_element?(lv, "#safety-report-missing")
    assert has_element?(lv, "#safety-report-questions", "Needed to accept")
    refute has_element?(lv, "#safety-report-accept-button[disabled]")

    lv |> form("#accept-form") |> render_submit()

    assert_received {:d4h, "POST", "/health-safety-reports", create}

    assert create
           |> Jason.decode!()
           |> Map.fetch!("customFieldValues")
           |> Enum.sort_by(& &1["id"]) ==
             Enum.sort_by(
               [
                 %{"id" => position.d4h_custom_field_id, "value" => "Team Leader"},
                 %{"id" => form7.d4h_custom_field_id, "value" => [2]},
                 %{"id" => compiled.d4h_custom_field_id, "value" => "Cameron Ruiz"},
                 %{"id" => approved.d4h_custom_field_id, "value" => "Alex Chen"}
               ],
               & &1["id"]
             )

    assert %{status: :accepted, custom_values: values} = Repo.reload!(report)
    assert values[id.(approved)] == "Alex Chen"
  end

  test "one written in D4H names its reporter, and Accept sends the answers before approving",
       %{conn: conn, team: team} do
    team = keyed(team)

    compiled =
      custom_field_fixture(team, %{
        target: "safety_report",
        title: "Report compiled by",
        required: true,
        filled_by: :reporter_name
      })

    action =
      custom_field_fixture(team, %{target: "safety_report", title: "Action", required: true})

    id = &Integer.to_string(&1.d4h_custom_field_id)

    report =
      safety_report_fixture(team, %{
        status: :waiting,
        d4h_safety_report_id: 700,
        custom_values: %{id.(compiled) => "Jordan Lee"}
      })

    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      path = String.replace(conn.request_path, ~r{^/v3/team/\d+}, "")
      send(test, {:d4h, conn.method, path, body})
      Req.Test.json(conn, %{"id" => 700, "approvedAt" => "1970-01-01T00:00:00Z"})
    end)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{report.id}")
    assert has_element?(lv, "#safety-report-reporter", "Jordan Lee")
    assert has_element?(lv, "#custom-field-#{id.(compiled)}[value='Jordan Lee']")

    lv |> form("#accept-form", fields: %{id.(action) => "Rope retired"}) |> render_submit()

    assert_received {:d4h, "PATCH", "/health-safety-reports/700", patch}

    assert Jason.decode!(patch) == %{
             "customFieldValues" => [
               %{"id" => action.d4h_custom_field_id, "value" => "Rope retired"}
             ]
           }

    assert_received {:d4h, "POST", "/health-safety-reports/700/approval", _approve}
    assert %{status: :accepted, custom_values: values} = Repo.reload!(report)
    assert values[id.(action)] == "Rope retired"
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

  test "a team admin following a link to a deleted report lands on Safety reports",
       %{conn: conn, team: team} do
    report = safety_report_fixture(team, %{status: :waiting, d4h_safety_report_id: nil})
    link = SafetyReport.link_token(report)
    Repo.delete!(report)

    {:ok, list, _html} =
      conn
      |> live(~p"/teams/#{team}/safety-reports/#{report.id}?#{[link: link]}")
      |> follow_redirect(conn)

    assert has_element?(list, "#flash-info", "That safety report is gone")

    # Without the email's link, or with another team's, it's a 404 like any other.
    assert_error_sent 404, fn -> get(conn, ~p"/teams/#{team}/safety-reports/#{report.id}") end

    other = team_fixture()
    theirs = SafetyReport.link_token(%SafetyReport{team_id: other.id, id: report.id})

    assert_error_sent 404, fn ->
      get(conn, ~p"/teams/#{team}/safety-reports/#{report.id}?#{[link: theirs]}")
    end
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
    in_d4h = [%{"d4h_document_id" => 901, "title" => "slope.jpg", "file_type" => "image/jpeg"}]

    accepted =
      safety_report_fixture(team, %{
        member_id: member.id,
        documents: in_d4h,
        d4h_safety_report_id: 41
      })

    others =
      safety_report_fixture(team, %{
        member_id: member_fixture(team).id,
        documents: in_d4h,
        d4h_safety_report_id: 42
      })

    team |> Ecto.Changeset.change(d4h_access_key: "team-key") |> Repo.update!()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      conn |> Plug.Conn.put_resp_content_type("image/jpeg") |> Plug.Conn.send_resp(200, "JPEG")
    end)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{accepted.id}")
    assert has_element?(lv, "#safety-report-document-901 img")
    own = get(conn, ~p"/teams/#{team}/safety-reports/#{accepted.id}/documents/901")
    assert response(own, 200) == "JPEG"
    missing = get(conn, ~p"/teams/#{team}/safety-reports/#{accepted.id}/documents/902")
    assert response(missing, 404)

    assert_error_sent 404, fn ->
      get(conn, ~p"/teams/#{team}/safety-reports/#{others.id}/documents/901")
    end

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/safety-reports/#{mine.id}")
    refute has_element?(lv, "#safety-report-accept")
    refute has_element?(lv, "#safety-report-decline")
    assert has_element?(lv, "#safety-report-change")
    assert has_element?(lv, "#safety-report-field-values", "Position")
    refute has_element?(lv, "#safety-report-field-values", "Form 7 sent")

    {:ok, _lv, html} =
      lv |> element("#safety-report-delete") |> render_click() |> follow_redirect(conn)

    assert html =~ "Safety report deleted."
    refute Repo.get(SafetyReport, mine.id)

    for path <- [
          ~p"/teams/#{team}/safety-reports/#{theirs.id}",
          ~p"/teams/#{team}/safety-reports/#{theirs.id}/edit"
        ] do
      assert_error_sent 404, fn -> get(conn, path) end
    end
  end
end
