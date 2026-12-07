defmodule Web.ActivityPhotosOffTest do
  # Not async: it turns the file store off, which is the app's config.
  use Web.ConnCase

  import App.AccountsFixtures
  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.Activity
  alias App.Operation.AddActivityPhotos

  # With no file store, a team has no activity photos anywhere (#1032): none on an
  # Overview, no Add photos, no file, and no row in Needs attention.
  setup %{conn: conn} do
    team = member_logins_team_fixture(%{activity_photos_enabled: true})
    admin = user_fixture()
    manager_fixture(team, %{email: admin.email})
    cam = member_fixture(team, %{name: "Cameron Ruiz", d4h_permission: 2})
    activity = activity_fixture(team, %{title: "Swiftwater training"})
    attendance_fixture(activity, cam)
    # Photos from before the store went: nothing shows them or counts them.
    waiting = activity_photo_fixture(activity, %{member_id: cam.id})
    accepted = activity_photo_fixture(activity, %{member_id: cam.id, status: :accepted})

    App.FileStoreOff.turn_off()

    %{
      conn: conn,
      team: team,
      admin: log_in_user(conn, admin),
      member: log_in_user(conn, user_fixture(%{email: cam.email})),
      cam: cam,
      activity: activity,
      waiting: waiting,
      accepted: accepted
    }
  end

  test "the one test every page asks says no", %{team: team, activity: activity, cam: cam} do
    refute AddActivityPhotos.available?(team)
    activity = Activity.put_logged_minutes(activity)
    now = DateTime.utc_now()

    refute AddActivityPhotos.may_add?(team, activity, %{team_admin?: true, member: nil}, now)
    refute AddActivityPhotos.may_add?(team, activity, %{team_admin?: false, member: cam}, now)
  end

  test "an activity's Overview shows no photos, no link, and no Add photos", ctx do
    %{team: team, activity: activity} = ctx

    for conn <- [ctx.admin, ctx.member] do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}")
      refute has_element?(lv, "#activity-photos")
      refute has_element?(lv, "#activity-photos-row")
      refute has_element?(lv, "#photos-waiting")
      refute has_element?(lv, "#photos-own")

      # The viewer's address opens the Overview alone.
      {:ok, lv, _html} =
        live(conn, ~p"/teams/#{team}/activities/#{activity.id}?#{[photo: ctx.accepted.id]}")

      refute has_element?(lv, "#photo-viewer")

      assert_error_sent 404, fn ->
        get(conn, ~p"/teams/#{team}/activities/#{activity.id}/photos/new")
      end
    end
  end

  test "no photo's file is served, waiting or accepted", ctx do
    %{team: team, activity: activity} = ctx

    for conn <- [ctx.admin, ctx.member], photo <- [ctx.waiting, ctx.accepted] do
      assert_error_sent 404, fn ->
        get(conn, ~p"/teams/#{team}/activities/#{activity.id}/photos/#{photo.id}/file")
      end
    end
  end

  test "Needs attention lists no photos waiting", ctx do
    {:ok, lv, _html} = live(ctx.admin, ~p"/teams/#{ctx.team}")
    refute has_element?(lv, "#attention-activity_photos-#{ctx.activity.id}")
  end
end
