defmodule App.Operation.SaveSafetyReportTest do
  use App.DataCase
  use Oban.Testing, repo: App.Repo, engine: Oban.Engines.Lite

  import App.DataFixtures

  alias App.Adapter.FileStore
  alias App.Model.Member
  alias App.Model.SafetyReportFile
  alias App.Operation.SaveSafetyReport
  alias App.Operation.SaveTeamNotification
  alias App.Worker.DeleteFilesWorker
  alias App.Worker.SendSafetyReportEmailWorker

  setup do
    team =
      member_logins_team_fixture()
      |> Ecto.Changeset.change(safety_reports_enabled: true)
      |> Repo.update!()

    %{
      team: team,
      writer: member_fixture(team, %{name: "Cameron Ruiz", email: "cameron@example.com"}),
      category: safety_report_category_fixture(team, %{title: "Near Miss"}),
      severity: safety_report_severity_fixture(team, %{title: "Nil"})
    }
  end

  test "offers D4H's severities as a scale, Nil to Fatality, with loss last", c do
    for {title, score} <- [
          {"Medical Treatment", 5},
          {"Severe Injuries", 10},
          {"Fatality", 1},
          {"Minor First Aid Only", 1},
          {"Damage (Loss)", 1}
        ],
        do: safety_report_severity_fixture(c.team, %{title: title, score: score})

    titles =
      c.team
      |> SaveSafetyReport.choices(nil, [])
      |> Map.fetch!(:severities)
      |> Enum.map(&elem(&1, 0))

    assert titles == [
             "Nil",
             "Minor First Aid Only",
             "Medical Treatment",
             "Severe Injuries",
             "Fatality",
             "Damage (Loss)"
           ]
  end

  defp write(c, member \\ nil) do
    activity = activity_fixture(c.team, %{title: "Missing hiker"})

    params = %{
      "activity_id" => to_string(activity.id),
      "starts_at_local" => "2026-10-30T16:20",
      "d4h_category_id" => to_string(c.category.d4h_category_id),
      "d4h_severity_id" => to_string(c.severity.d4h_severity_id),
      "description" => "Cameron twisted an ankle on the scree."
    }

    {:ok, report} =
      SaveSafetyReport.write(member || c.writer, params, [], SaveSafetyReport.choices(c.team))

    report
  end

  defp emails do
    receive do
      {:email, email} -> [email | emails()]
    after
      0 -> []
    end
  end

  test "every team admin gets an email at once, with who, category, severity, and when", c do
    logged_in_manager_fixture(c.team, %{name: "Alex Chen", email: "alex@example.com"})
    logged_in_manager_fixture(c.team, %{name: "Sam Lee", email: "sam@example.com"})
    report = write(c)

    emails = emails()

    assert emails |> Enum.map(&(&1.to |> hd() |> elem(1))) |> Enum.sort() ==
             ["alex@example.com", "sam@example.com"]

    email = hd(emails)
    assert email.subject == "Safety report: Near Miss on Missing hiker"
    assert email.text_body =~ "Cameron Ruiz sent a safety report on Missing hiker."
    assert email.text_body =~ "Near Miss · Nil\nFri Oct 30, 2026, 16:20"
    assert email.text_body =~ "/teams/#{c.team.subdomain}/safety-reports/#{report.id}?link="
    refute email.text_body =~ "ankle"
    assert email.reply_to == {"Cameron Ruiz", "cameron@example.com"}
  end

  test "a team admin whose D4H email ends in a space gets it, trimmed", c do
    alex = logged_in_manager_fixture(c.team, %{name: "Alex Chen", email: "alex@example.com"})
    alex |> Ecto.Changeset.change(email: "alex@example.com ") |> Repo.update!()

    write(c)
    assert [%{to: [{"Alex Chen", "alex@example.com"}]}] = emails()
  end

  test "the team admins picked get it, and Nobody sends none", c do
    alex = logged_in_manager_fixture(c.team, %{name: "Alex Chen", email: "alex@example.com"})
    logged_in_manager_fixture(c.team, %{name: "Sam Lee", email: "sam@example.com"})

    {:ok, _team} = SaveTeamNotification.save(c.team, :safety_reports, :picked, [alex.id])
    write(c)
    assert [%{to: [{"Alex Chen", "alex@example.com"}]}] = emails()

    {:ok, _team} = SaveTeamNotification.save(c.team, :safety_reports, :nobody, [])
    write(c)
    assert emails() == []
  end

  test "a team admin's own report emails the other team admins, not them", c do
    me = logged_in_manager_fixture(c.team, %{name: "Alex Chen", email: "alex@example.com"})
    logged_in_manager_fixture(c.team, %{name: "Sam Lee", email: "sam@example.com"})

    write(c, me)
    assert [%{to: [{"Sam Lee", "sam@example.com"}]}] = emails()
  end

  test "a queued email skips a reader who has since taken the writer's email", c do
    alex = logged_in_manager_fixture(c.team, %{name: "Alex Chen", email: "alex@example.com"})
    report = write(c)
    assert [_email] = emails()

    alex |> Ecto.Changeset.change(email: "Cameron@example.com") |> Repo.update!()

    App.AccountsFixtures.user_fixture(%{
      email: "cameron@example.com",
      last_seen_at: DateTime.utc_now(:second)
    })

    job = %Oban.Job{args: %{"safety_report_id" => report.id, "member_id" => alex.id}}
    assert SendSafetyReportEmailWorker.perform(job) == :ok
    assert emails() == []
  end

  test "a report missing what happened, with a PDF, returns its errors and sends nothing", c do
    files = [%{bytes: "%PDF-1.7 slope", file_name: "slope.pdf"}]
    params = %{"d4h_category_id" => to_string(c.category.d4h_category_id)}

    assert {:error, %Ecto.Changeset{valid?: false}} =
             SaveSafetyReport.write(c.writer, params, files, SaveSafetyReport.choices(c.team))

    assert emails() == []
  end

  test "email_to/2 leaves out anyone with the writer's email" do
    writer = %Member{id: 1, email: "Cameron@example.com "}
    twin = %Member{id: 2, email: "cameron@example.com"}
    alex = %Member{id: 3, email: "alex@example.com"}

    assert SaveSafetyReport.email_to([twin, alex], writer) == [alex]
    assert SaveSafetyReport.email_to([alex], %Member{id: 4, email: nil}) == [alex]
  end

  defp params(c) do
    activity = activity_fixture(c.team, %{title: "Missing hiker"})

    %{
      "activity_id" => to_string(activity.id),
      "starts_at_local" => "2026-10-30T16:20",
      "d4h_category_id" => to_string(c.category.d4h_category_id),
      "d4h_severity_id" => to_string(c.severity.d4h_severity_id),
      "description" => "Cameron twisted an ankle on the scree."
    }
  end

  defp with_file(c) do
    files = [%{bytes: "%PDF-1.7 slope", file_name: "slope.pdf"}]

    {:ok, report} =
      SaveSafetyReport.write(c.writer, params(c), files, SaveSafetyReport.choices(c.team))

    report = Repo.preload(report, :files, force: true)
    [file] = report.files
    {report, file, SafetyReportFile.key(report, file)}
  end

  defp queues_delete(report, key, fun) do
    Oban.Testing.with_testing_mode(:manual, fn ->
      fun.()
      assert_enqueued(worker: DeleteFilesWorker, args: %{keys: [key]})
    end)

    assert Repo.all(SafetyReportFile) == []
    assert {:ok, "%PDF-1.7 slope"} = FileStore.get(key)
    assert :ok = perform_job(DeleteFilesWorker, %{keys: [key]})
    assert {:error, :not_found} = FileStore.get(key)
    report
  end

  test "accept, decline, delete, and a removed file queue the files' delete", c do
    user = App.AccountsFixtures.user_fixture()
    now = DateTime.utc_now()

    {report, _file, key} = with_file(c)
    queues_delete(report, key, fn -> SaveSafetyReport.delete_all_files(report) end)

    {report, _file, key} = with_file(c)

    queues_delete(report, key, fn ->
      assert {:ok, _} = SaveSafetyReport.decline(c.team, report, "A duplicate.", user, now)
    end)

    {report, _file, key} = with_file(c)
    queues_delete(report, key, fn -> assert :ok = SaveSafetyReport.delete(c.team, report) end)

    {report, _file, key} = with_file(c)

    queues_delete(report, key, fn ->
      assert :ok = SaveSafetyReport.delete_own(c.writer, report)
    end)

    {report, file, key} = with_file(c)

    queues_delete(report, key, fn ->
      assert {:ok, _} =
               SaveSafetyReport.change(
                 c.team,
                 report,
                 params(c),
                 [],
                 [file.id],
                 SaveSafetyReport.choices(c.team, report, [])
               )
    end)
  end
end
