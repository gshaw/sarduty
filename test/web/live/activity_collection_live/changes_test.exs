defmodule Web.ActivityCollectionLive.ChangesTest do
  # An open Activities list follows changes made elsewhere (#1183). This test's process is
  # the other browser: what it changes, the page hears.
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.Activity
  alias App.Model.Team
  alias App.Repo

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    activity = activity_fixture(team, %{title: "Rope practice"})
    %{conn: log_in_user(conn, user), team: team, activity: activity}
  end

  defp open(ctx, query \\ "when=all"),
    do: live(ctx.conn, "/teams/#{ctx.team.subdomain}/activities?#{query}")

  defp retitle!(activity, title),
    do: activity |> Ecto.Changeset.change(title: title) |> Repo.update!()

  defp quiet?(lv, change) do
    :erlang.trace(lv.pid, true, [:receive])
    change.()
    render(lv)
    refute_receive {:trace, _pid, :receive, :reload_activities}, 150
    :erlang.trace(lv.pid, false, [:receive])
    true
  end

  test "a change elsewhere shows on the list, on the page and filters open", ctx do
    hour = DateTime.truncate(DateTime.utc_now(), :second)

    drills =
      for n <- 1..51 do
        started_at = DateTime.add(hour, n - 60, :day)

        activity_fixture(ctx.team, %{
          title: "Rope drill #{n}",
          started_at: started_at,
          finished_at: DateTime.add(started_at, 1, :hour)
        })
      end

    activity_fixture(ctx.team, %{title: "Rope drill social", activity_kind: "event"})
    last = List.last(drills)
    query = "when=all&activity=exercise&q=drill&sort=date&page=2"
    {:ok, lv, _html} = open(ctx, query)

    assert has_element?(lv, "#activity-#{last.id}", "Rope drill 51")
    refute has_element?(lv, "#activity-#{hd(drills).id}")

    reloads(lv, fn ->
      retitle!(last, "Rope drill, night")
      Activity.changed(last)
    end)

    assert has_element?(lv, "#activity-#{last.id}", "Rope drill, night")
    refute_patched(lv)
    refute has_element?(lv, "#activity-#{hd(drills).id}")
    refute has_element?(lv, "#activity_collection", "Rope drill social")
    refute has_element?(lv, "#activity_collection", "Rope practice")
  end

  test "a burst of changes reloads the list once", ctx do
    {:ok, lv, _html} = open(ctx)

    count =
      reloads(
        lv,
        fn -> for _reply <- 1..5, do: Activity.changed(ctx.activity) end,
        200
      )

    assert count == 1
  end

  test "the sync's activity changes reload it; other lists and news don't", ctx do
    {:ok, lv, _html} = open(ctx)

    reloads(lv, fn ->
      retitle!(ctx.activity, "Copied from D4H")
      Team.synced(ctx.team.id, ["incidents"])
    end)

    assert has_element?(lv, "#activity-#{ctx.activity.id}", "Copied from D4H")
    retitle!(ctx.activity, "Not told yet")

    assert quiet?(lv, fn ->
             Team.synced(ctx.team.id, ["members", "whiteboard"])
             Team.refreshed(ctx.team)
             Team.to_do_changed(ctx.team.id)
           end)

    assert has_element?(lv, "#activity-#{ctx.activity.id}", "Copied from D4H")
  end
end
