defmodule Web.ActivityLive.ChangesTest do
  # An open activity page follows changes made elsewhere (#1183). This test's process is
  # the other browser: what it changes, the page hears.
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.Activity
  alias App.Model.Attendance
  alias App.Model.AttendanceScan
  alias App.Model.Team
  alias App.Repo

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    activity = activity_fixture(team, %{started_at: hours_from_now(72)})
    cameron = member_fixture(team, %{name: "Cameron Ruiz"})
    frankie = member_fixture(team, %{name: "Frankie Moore"})
    for m <- [cameron, frankie], do: attendance_fixture(activity, m, %{status: "requested"})

    %{
      conn: log_in_user(conn, user),
      team: team,
      activity: activity,
      cameron: cameron,
      frankie: frankie
    }
  end

  defp hours_from_now(hours),
    do: DateTime.utc_now() |> DateTime.add(hours * 3600) |> DateTime.truncate(:second)

  defp page(ctx, tab \\ ""), do: ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}" <> tab

  defp retitle!(activity, title),
    do: activity |> Ecto.Changeset.change(title: title) |> Repo.update!()

  defp checked?(lv, member),
    do: has_element?(lv, ~s|#members-select-#{member.id}[checked]|)

  test "a change elsewhere shows on every tab", ctx do
    for tab <- ["", "/members", "/equipment", "/fields", "/history"] do
      {:ok, lv, _html} = live(ctx.conn, page(ctx, tab))
      title = "Rope practice#{String.replace(tab, "/", " ")}"

      reloads(lv, fn ->
        retitle!(ctx.activity, title)
        Activity.changed(ctx.activity)
      end)

      assert has_element?(lv, "h1", title)
    end
  end

  test "another activity's change doesn't reload it", ctx do
    {:ok, lv, _html} = live(ctx.conn, page(ctx))

    :erlang.trace(lv.pid, true, [:receive])
    ctx.team |> activity_fixture() |> Activity.changed()
    render(lv)
    Process.sleep(150)
    refute_received {:trace, _pid, :receive, :reload_activity}
    :erlang.trace(lv.pid, false, [:receive])
  end

  test "a burst of changes reloads the page once", ctx do
    {:ok, lv, _html} = live(ctx.conn, page(ctx, "/members"))

    count =
      reloads(
        lv,
        fn -> for _scan <- 1..5, do: Activity.changed(ctx.activity) end,
        200
      )

    assert count == 1
  end

  test "ticks stay through a reload, but not for a member who left", ctx do
    nell = member_fixture(ctx.team, %{name: "Nell Ortiz"})
    {:ok, lv, _html} = live(ctx.conn, page(ctx, "/members"))

    lv
    |> form("#members-change-form")
    |> render_change(%{"member_ids" => [to_string(ctx.cameron.id), to_string(ctx.frankie.id)]})

    reloads(lv, fn ->
      Attendance |> Repo.get_by!(member_id: ctx.frankie.id) |> Repo.delete!()
      attendance_fixture(ctx.activity, nell, %{status: "requested"})
      Activity.changed(ctx.activity)
    end)

    assert has_element?(lv, "#member-row-#{nell.id}")
    refute has_element?(lv, "#member-row-#{ctx.frankie.id}")
    assert checked?(lv, ctx.cameron)
    refute checked?(lv, nell)

    # The ticks went with the reload: the button counts one.
    lv
    |> form("#members-change-form", %{"change" => "ask"})
    |> render_submit()

    assert_patch(lv, page(ctx, "/members/ask"))
    assert has_element?(lv, "#ask-to", "Cameron Ruiz")
    refute has_element?(lv, "#ask-to", "Frankie Moore")
  end

  test "an open step stays open, with what was typed", ctx do
    {:ok, lv, _html} = live(ctx.conn, page(ctx, "/members"))

    lv
    |> form("#members-change-form", %{
      "member_ids" => [to_string(ctx.cameron.id)],
      "change" => "ask"
    })
    |> render_submit()

    assert_patch(lv, page(ctx, "/members/ask"))
    lv |> form("#ask-form") |> render_change(%{"message" => "Bring a headlamp."})

    reloads(lv, fn ->
      retitle!(ctx.activity, "Night navigation")
      Activity.changed(ctx.activity)
    end)

    assert has_element?(lv, "#ask-form")
    assert has_element?(lv, "#ask-message", "Bring a headlamp.")
    assert page_title(lv) =~ "Night navigation · Ask for a reply"
  end

  test "the sync's changes reload it when they can touch the activity", ctx do
    {:ok, lv, _html} = live(ctx.conn, page(ctx))

    reloads(lv, fn ->
      retitle!(ctx.activity, "Copied from D4H")
      Team.synced(ctx.team.id, ["exercises"])
    end)

    assert has_element?(lv, "h1", "Copied from D4H")

    :erlang.trace(lv.pid, true, [:receive])
    Team.synced(ctx.team.id, ["members", "whiteboard"])
    render(lv)
    Process.sleep(150)
    refute_received {:trace, _pid, :receive, :reload_activity}
    :erlang.trace(lv.pid, false, [:receive])
  end

  test "a member is sent to the list when the activity is deleted" do
    %{team: team, user: user} = member_with_login_fixture()
    activity = activity_fixture(team, %{started_at: hours_from_now(72)})

    {:ok, lv, _html} =
      build_conn()
      |> log_in_user(user)
      |> live(~p"/teams/#{team}/activities/#{activity.id}")

    activity
    |> Ecto.Changeset.change(deleted_at: DateTime.truncate(DateTime.utc_now(), :second))
    |> Repo.update!()

    Activity.changed(activity)

    flash = assert_redirect(lv, ~p"/teams/#{team}/activities", 2000)
    assert flash["info"] == "This activity was deleted."
  end

  test "the Attendance page follows a scan and the sync", ctx do
    activity = activity_fixture(ctx.team)
    raj = member_fixture(ctx.team, %{name: "Raj Patel"})
    attendance_fixture(activity, raj, %{status: "attending"})

    {:ok, lv, _html} =
      live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{activity.id}/attendance")

    assert has_element?(lv, "#yet-to-arrive-member-#{raj.id}")

    AttendanceScan.insert!(%AttendanceScan{
      team_id: ctx.team.id,
      activity_id: activity.id,
      member_id: raj.id,
      kind: "arrived",
      method: "name",
      scanned_at: DateTime.utc_now()
    })

    assert has_element?(lv, "#yet-to-arrive-none")

    retitle!(activity, "Called out")
    Team.synced(ctx.team.id, ["incidents"])
    assert has_element?(lv, "h1", "Called out")
  end
end
