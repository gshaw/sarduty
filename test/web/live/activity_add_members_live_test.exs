defmodule Web.ActivityAddMembersLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.AttendanceStub
  alias App.Model.Attendance
  alias App.Model.ChangeSet
  alias App.Repo

  # A team admin adds members to a coming activity (#564), with D4H stubbed.
  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture(%{team: %{d4h_access_key: "team-key"}})
    starts = DateTime.utc_now() |> DateTime.add(3, :day) |> DateTime.truncate(:second)

    activity =
      activity_fixture(team, %{
        title: "Boat handling night",
        started_at: starts,
        finished_at: DateTime.add(starts, 3, :hour)
      })

    boats = group_fixture(team, %{title: "Boat Operators"})
    eli = member_fixture(team, %{name: "Eli Haddad"})
    wren = member_fixture(team, %{name: "Wren Adams"})
    dana = member_fixture(team, %{name: "Dana Clark"})
    jo = member_fixture(team, %{name: "Jo Park"})
    gerry = member_fixture(team, %{name: "Gerry Test"})
    for m <- [eli, wren, dana, jo], do: group_member_fixture(boats, m)
    attendance_fixture(activity, dana, %{status: "requested"})
    day = Date.add(Date.utc_today(), 3)
    away_period_fixture(jo, Date.add(day, -2), Date.add(day, 2))

    %{
      conn: log_in_user(conn, user),
      team: team,
      activity: activity,
      boats: boats,
      eli: eli,
      wren: wren,
      dana: dana,
      jo: jo,
      gerry: gerry
    }
  end

  defp path(ctx), do: ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}/members/add"

  # A pick lists its members at once, checked (#905): no Add member or Add group button.
  defp pick(lv, :group, id),
    do: lv |> element("#add-group-form") |> render_change(%{"group-id" => to_string(id)})

  defp pick(lv, :member, id),
    do: lv |> element("#add-member-form") |> render_change(%{"member-id" => to_string(id)})

  defp tick(lv, members),
    do:
      lv
      |> form("#members-add-form")
      |> render_change(%{"member_ids" => Enum.map(members, &to_string(&1.id))})

  test "by group and by name, listed checked, naming who the group left out", ctx do
    {:ok, lv, _html} = live(ctx.conn, path(ctx))
    assert has_element?(lv, "#members-nothing-to-add", "They stay under Not added yet, checked")
    refute has_element?(lv, "#add-member")
    refute has_element?(lv, "#add-group")

    pick(lv, :group, ctx.boats.id)
    pick(lv, :member, ctx.gerry.id)

    assert has_element?(lv, "#to-add-#{ctx.eli.id}", "In the Boat Operators group")
    assert has_element?(lv, "#to-add-#{ctx.gerry.id}", "By name")
    assert has_element?(lv, "#members-to-add-table-select-all")
    assert has_element?(lv, "#add-select-#{ctx.wren.id}[checked]")

    assert has_element?(
             lv,
             ~s|#members-cancel[href="#{~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}/members"}"]|
           )

    assert has_element?(
             lv,
             "#left-out-on-activity",
             "On the activity already, so left out: Dana Clark."
           )

    assert has_element?(lv, "#left-out-away", "so left out: Jo Park. Find them by name")
    refute has_element?(lv, "#to-add-#{ctx.jo.id}")
    assert has_element?(lv, "#members-send", "Add 3 members")

    # Unchecking keeps the row and leaves it out of the count.
    tick(lv, [ctx.eli, ctx.gerry])
    assert has_element?(lv, "#to-add-#{ctx.wren.id}")
    refute has_element?(lv, "#add-select-#{ctx.wren.id}[checked]")
    assert has_element?(lv, "#members-send", "Add 2 members")

    # Picking the group again checks its members again.
    pick(lv, :group, ctx.boats.id)
    assert has_element?(lv, "#add-select-#{ctx.wren.id}[checked]")
    assert has_element?(lv, "#members-send", "Add 3 members")

    # With nothing checked, the button counts 0 and adds nobody.
    tick(lv, [])
    assert has_element?(lv, "#members-send[disabled]", "Add 0 members")

    # By name, someone away goes after all.
    pick(lv, :member, ctx.jo.id)
    assert has_element?(lv, "#to-add-#{ctx.jo.id}", "By name")
    refute has_element?(lv, "#left-out-away")
  end

  test "only the checked members are added", ctx do
    AttendanceStub.stub([])
    {:ok, lv, _html} = live(ctx.conn, path(ctx))
    pick(lv, :group, ctx.boats.id)
    pick(lv, :member, ctx.gerry.id)

    lv
    |> form("#members-add-form")
    |> render_submit(%{"member_ids" => [to_string(ctx.eli.id), to_string(ctx.gerry.id)]})

    {_path, flash} = assert_redirect(lv)
    assert flash["info"] == "2 members added. Nobody was emailed."
    added = for a <- Repo.all(Attendance), a.member_id != ctx.dana.id, do: a.member_id
    assert Enum.sort(added) == Enum.sort([ctx.eli.id, ctx.gerry.id])
  end

  test "adding writes D4H and the copy, and says nobody was emailed", ctx do
    AttendanceStub.stub([])
    {:ok, lv, _html} = live(ctx.conn, path(ctx))
    pick(lv, :group, ctx.boats.id)
    pick(lv, :member, ctx.gerry.id)

    lv |> form("#members-add-form") |> render_submit()

    {path, flash} = assert_redirect(lv)
    assert path == ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}/members"
    assert flash["info"] == "3 members added. Nobody was emailed."

    for _ <- 1..3, do: assert_received({:d4h_write, :create, %{"status" => "REQUESTED"}})
    refute_received {:d4h_write, _, _}

    added = for a <- Repo.all(Attendance), a.status == "requested", do: a.member_id
    assert Enum.sort(added) == Enum.sort([ctx.eli.id, ctx.wren.id, ctx.gerry.id, ctx.dana.id])
    assert %ChangeSet{source: :invite} = Repo.get_by!(ChangeSet, activity_id: ctx.activity.id)

    {:ok, lv, _html} =
      live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}/members")

    assert has_element?(lv, "#members-table #member-row-#{ctx.eli.id}")
  end

  test "a published activity sends the visitor back", ctx do
    ctx.activity |> Ecto.Changeset.change(is_published: true) |> Repo.update!()

    assert {:error, {:live_redirect, %{to: to, flash: flash}}} = live(ctx.conn, path(ctx))
    assert to == ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}/members"

    assert flash["error"] ==
             "Published, so nobody can be added. Select Unpublish activity on its page first."
  end

  test "after the start, members are added as attended, with the activity's times (B)", ctx do
    started = ~U[2026-10-27 02:00:00Z]

    ctx.activity
    |> Ecto.Changeset.change(started_at: started, finished_at: ~U[2026-10-27 04:30:00Z])
    |> Repo.update!()

    AttendanceStub.stub([])
    {:ok, lv, _html} = live(ctx.conn, path(ctx))
    pick(lv, :member, ctx.gerry.id)

    assert has_element?(
             lv,
             "#members-add-attended",
             "They're added as attended, with the activity's times, 19:00 to 21:30. SAR Duty emails nobody."
           )

    lv |> form("#members-add-form") |> render_submit()
    {_path, flash} = assert_redirect(lv)
    assert flash["info"] == "1 member added. Nobody was emailed."
    assert_received {:d4h_write, :create, %{"status" => "ATTENDING"}}
    assert %Attendance{status: "attending"} = Repo.get_by!(Attendance, member_id: ctx.gerry.id)
  end

  # Team pages are for team admins, so a member sends it no event either.
  test "a member gets nothing" do
    %{user: user, team: team} = member_with_login_fixture()
    activity = activity_fixture(team, %{started_at: DateTime.add(DateTime.utc_now(), 3, :day)})
    conn = log_in_user(build_conn(), user)

    assert_error_sent 404, fn ->
      get(conn, ~p"/teams/#{team}/activities/#{activity.id}/members/add")
    end
  end
end
