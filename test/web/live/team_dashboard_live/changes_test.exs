defmodule Web.TeamDashboardLive.ChangesTest do
  # An open Dashboard follows changes made elsewhere (#1183). This test's process is the
  # other browser: what it changes, the page hears.
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.Activity
  alias App.Model.Attendance
  alias App.Model.Team
  alias App.Operation.AddOwnPhoto
  alias App.Operation.SaveCertificate
  alias App.Operation.SaveChore
  alias App.Operation.SaveSafetyReport
  alias App.Repo

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()

    team =
      team
      |> Ecto.Changeset.change(
        member_logins: true,
        chores_enabled: true,
        certificates_enabled: true,
        safety_reports_enabled: true,
        member_photos_enabled: true
      )
      |> Repo.update!()

    %{conn: log_in_user(conn, user), user: user, team: team}
  end

  defp hours_from_now(hours),
    do: DateTime.utc_now() |> DateTime.add(hours, :hour) |> DateTime.truncate(:second)

  defp soon(team, title, hours \\ 3) do
    started_at = hours_from_now(hours)

    activity_fixture(team, %{
      title: title,
      started_at: started_at,
      finished_at: DateTime.add(started_at, 2, :hour)
    })
  end

  defp open(ctx), do: live(ctx.conn, ~p"/teams/#{ctx.team}")

  defp today(team), do: Service.Period.today(DateTime.utc_now(), team.timezone)

  defp quiet?(lv, change) do
    :erlang.trace(lv.pid, true, [:receive])
    change.()
    render(lv)
    Process.sleep(150)
    :erlang.trace(lv.pid, false, [:receive])
    refute_received {:trace, _pid, :receive, :reload_dashboard}
    true
  end

  test "a reply elsewhere recounts Next up", ctx do
    activity = soon(ctx.team, "Rope practice")
    row = attendance_fixture(activity, member_fixture(ctx.team), %{status: "requested"})
    {:ok, lv, _html} = open(ctx)
    refute has_element?(lv, "#next-up-hint", " · 1 signed up")

    reloads(lv, fn ->
      row |> Ecto.Changeset.change(status: "attending") |> Repo.update!()
      Activity.changed(activity)
    end)

    assert has_element?(lv, "#next-up-hint", " · 1 signed up")
  end

  test "a change to another activity reloads it too: Coming up changes", ctx do
    activity = soon(ctx.team, "Swiftwater", 72)
    {:ok, lv, _html} = open(ctx)
    assert has_element?(lv, "#coming-up", "Swiftwater")

    reloads(lv, fn ->
      activity |> Ecto.Changeset.change(title: "Swiftwater rescue") |> Repo.update!()
      Activity.changed(activity)
    end)

    assert has_element?(lv, "#coming-up", "Swiftwater rescue")
  end

  test "a chore, certificate, safety report, or photo sent elsewhere needs attention", ctx do
    member = ctx.team |> member_fixture() |> Repo.preload(:team)
    {:ok, lv, _html} = open(ctx)

    category = chore_category_fixture(ctx.team)

    params = %{
      "chore_category_id" => to_string(category.id),
      "description" => "Truck 1 wash",
      "date" => ctx.team |> today() |> Date.add(-1) |> Date.to_iso8601(),
      "time" => "1h"
    }

    reloads(lv, fn ->
      {:ok, _chores} = SaveChore.log(ctx.team, member, [member], params, today(ctx.team), :member)
    end)

    assert has_element?(lv, "#attention-chores", "1 chore to accept")

    qualification = qualification_fixture(ctx.team)
    file = %{bytes: png_fixture(40, 30), file_name: "scan.png"}

    certificate = %{
      "qualification_id" => to_string(qualification.id),
      "starts_on" => "2026-10-18"
    }

    reloads(lv, fn -> {:ok, _sent} = SaveCertificate.send(member, certificate, file) end)
    assert has_element?(lv, "#attention-certificates", "1 certificate to accept")

    report = %{
      "activity_id" => to_string(activity_fixture(ctx.team).id),
      "starts_at_local" => "2026-10-30T16:20",
      "d4h_category_id" => to_string(safety_report_category_fixture(ctx.team).d4h_category_id),
      "d4h_severity_id" => to_string(safety_report_severity_fixture(ctx.team).d4h_severity_id),
      "description" => "Twisted an ankle on the scree."
    }

    reloads(lv, fn ->
      {:ok, _report} =
        SaveSafetyReport.write(member, report, [], SaveSafetyReport.choices(ctx.team))
    end)

    assert has_element?(lv, "#attention-safety_reports", "1 safety report to accept")

    {:ok, taken} = 800 |> png_fixture(600) |> Service.MemberPhoto.prepare()

    reloads(lv, fn ->
      {:ok, _photo} = AddOwnPhoto.call(member, taken, {0, %{x: 0.5, y: 0.5, side: 1.0}})
    end)

    assert has_element?(lv, "#attention-member_photos", "1 member photo waiting")
  end

  test "a burst of changes reloads once", ctx do
    activity = soon(ctx.team, "Rope practice")
    {:ok, lv, _html} = open(ctx)

    burst = fn ->
      for _scan <- 1..5, do: Activity.changed(activity)
      Team.to_do_changed(ctx.team.id)
    end

    assert reloads(lv, burst, 200) == 1
  end

  test "another team's changes do nothing", ctx do
    other = team_fixture()
    {:ok, lv, _html} = open(ctx)

    assert quiet?(lv, fn ->
             other |> activity_fixture() |> Activity.changed()
             Team.to_do_changed(other.id)
             Team.refreshed(%{other | d4h_refresh_result: "OK"})
           end)
  end

  test "the expanded Needs attention list and its Snooze stay through a reload", ctx do
    team =
      ctx.team
      |> Ecto.Changeset.change(
        d4h_refresh_result: "Error: No access key. Save one in team settings.",
        not_seen_days: 180
      )
      |> Repo.update!()

    member = member_fixture(team, %{phone: nil})
    member_fixture(team, %{joined_at: ~U[2024-01-01 00:00:00Z]})
    category = chore_category_fixture(team)
    chore_fixture(member, category)
    qualification = qualification_fixture(team)
    certificate_fixture(member, qualification)
    qualification_award_fixture(qualification, member, %{ends_at: hours_from_now(24 * 10)})

    activity_fixture(team, %{
      started_at: hours_from_now(-48),
      finished_at: hours_from_now(-46),
      is_published: false
    })

    safety_report_fixture(team, %{status: :waiting, d4h_safety_report_id: nil})
    member_photo_fixture(member)

    {:ok, lv, _html} = open(ctx)
    assert has_element?(lv, "#attention-more")
    lv |> element("#attention-more") |> render_click()
    refute has_element?(lv, "#attention-more")
    shown = lv |> element("#needs-attention-list") |> render() |> count_items()

    reloads(lv, fn ->
      chore_fixture(member, category, %{description: "Radio check"})
      Team.to_do_changed(team.id)
    end)

    refute has_element?(lv, "#attention-more")
    assert lv |> element("#needs-attention-list") |> render() |> count_items() == shown
    assert has_element?(lv, "#attention-chores", "2 chores to accept")
    assert has_element?(lv, "#snooze-drafts[data-confirm]")

    lv |> element("#snooze-drafts") |> render_click(%{"choice" => "day"})
    refute has_element?(lv, "#attention-drafts")
  end

  defp count_items(html),
    do: html |> LazyHTML.from_fragment() |> LazyHTML.query("li[id^=attention-]") |> Enum.count()

  test "the sync still reloads the whole page, on the team's topic", ctx do
    {:ok, lv, _html} = open(ctx)
    soon(ctx.team, "Rope practice")

    Team.refreshed(%{ctx.team | d4h_refresh_result: "OK"})

    assert has_element?(lv, "#next-up", "Rope practice")
  end

  describe "for a member" do
    setup %{conn: conn} do
      %{team: team, member: member, user: user} = member_with_login_fixture()
      %{conn: log_in_user(conn, user), team: team, member: member, admin: user}
    end

    test "a team admin's decline elsewhere lands in For you to do", ctx do
      chore = chore_fixture(ctx.member, chore_category_fixture(ctx.team))
      {:ok, lv, _html} = open(ctx)
      refute has_element?(lv, "#to-do-declined-chores")

      reloads(lv, fn ->
        {:ok, _chore} =
          SaveChore.decline(ctx.team, chore, "Not a chore.", ctx.admin, DateTime.utc_now())
      end)

      assert has_element?(lv, "#to-do-declined-chores", "Your chore was declined")
    end

    test "a reply being changed stays open through a reload", ctx do
      answered = soon(ctx.team, "Swiftwater", 50)
      attendance_fixture(answered, ctx.member, %{status: "absent"})
      other = soon(ctx.team, "Rope practice", 72)
      {:ok, lv, _html} = open(ctx)

      lv |> element("#coming-up-reply-#{answered.id}-change") |> render_click()
      assert has_element?(lv, "#coming-up-reply-#{answered.id}-yes")

      reloads(lv, fn ->
        other |> Ecto.Changeset.change(title: "Rope rescue") |> Repo.update!()
        Activity.changed(other)
      end)

      assert has_element?(lv, "#coming-up", "Rope rescue")
      assert has_element?(lv, "#coming-up-reply-#{answered.id}-yes")
      assert Repo.get_by!(Attendance, member_id: ctx.member.id).status == "absent"
    end
  end
end
