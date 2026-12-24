defmodule Web.ActivityLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.AttendanceStub
  alias App.Model.Activity
  alias App.Model.AttendanceScan
  alias App.Operation.SetMapsApp
  alias App.Repo

  test "renders activity page", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    activity = activity_fixture(team)

    {:ok, lv, html} =
      conn
      |> log_in_user(user)
      |> live(~p"/teams/#{team}/activities/#{activity.id}")

    assert html =~ activity.title
    assert has_element?(lv, "#activity-actions")
    assert has_element?(lv, "#activity-map circle")
    refute has_element?(lv, "#deleted-in-d4h")
    assert has_element?(lv, "#activity-change-tags")
    refute has_element?(lv, "#activity-tags-locked")
    # Add to calendar sits under Start, with its icon in the arrow's place.
    assert has_element?(lv, "#activity-calendar.has-mark .link-mark.icon-calendar-plus")
  end

  test "tabs above both columns: Members, Equipment, and History", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    activity = activity_fixture(team)
    conn = log_in_user(conn, user)
    tabs = ~s{nav[aria-label="Activity"] a}

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")
    assert has_element?(lv, ~s{#{tabs}[aria-current="page"]}, "Members")
    assert has_element?(lv, "#activity-members")
    refute has_element?(lv, "#activity-equipment")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/equipment")
    assert has_element?(lv, ~s{#{tabs}[aria-current="page"]}, "Equipment")
    assert has_element?(lv, "#activity-equipment")
    refute has_element?(lv, "#activity-members")

    # The activity stays on screen on every tab; a phone shows the facts and Actions on
    # Overview only, by the columns' is-overview class.
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/history")
    assert has_element?(lv, ~s{#{tabs}[aria-current="page"]}, "History")
    assert has_element?(lv, "#activity-history-empty")
    assert has_element?(lv, "#activity-panel")
    assert has_element?(lv, ".activity-columns:not(.is-overview) #activity-facts")
    refute has_element?(lv, ".activity-columns-main nav.tabs")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}")
    assert has_element?(lv, ".activity-columns.is-overview #activity-facts")
  end

  test "a chore activity's kind is Chores (#575), and its duration its chores (#848)",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    activity = chore_activity_fixture(team, [60, 45])

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities/#{activity.id}")

    assert has_element?(lv, ".badge-chores", "Chores")
    refute has_element?(lv, ".badge-event")
    # D4H's event lasts no time.
    assert has_element?(lv, "#activity-duration", "1h 45m")
  end

  test "opens the latitude and longitude in maps, or the address without them", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    conn = log_in_user(conn, user)
    pinned = activity_fixture(team, %{title: "Rope practice"})
    unpinned = activity_fixture(team, %{coordinate: Activity.null_island()})

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{pinned.id}/members")

    assert has_element?(
             lv,
             ~s|#activity-maps[href$="query=49.1%2C-123.1"]|,
             "Open in Google Maps"
           )

    assert has_element?(lv, ~s|#activity-copy-coordinate[value="49.1,-123.1"]|)
    assert has_element?(lv, ~s|#activity-copy-address[value="123 Main St"]|)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{unpinned.id}/members")
    assert has_element?(lv, ~s|#activity-maps[href$="query=123+Main+St"]|)
    refute has_element?(lv, "#activity-copy-coordinate")
  end

  test "opens places in Apple Maps for an account that chose it", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    {:ok, user} = SetMapsApp.call(user, "apple")
    activity = activity_fixture(team, %{title: "Rope practice"})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities/#{activity.id}")

    assert has_element?(
             lv,
             ~s|#activity-maps[href*="ll=49.1%2C-123.1&q=Rope+practice"]|,
             "Open in Apple Maps"
           )
  end

  test "Take attendance is under the title for a team admin, and Send attendance in Actions",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    activity = activity_fixture(team)

    AttendanceScan.insert!(%AttendanceScan{
      team_id: team.id,
      activity_id: activity.id,
      member_id: member_fixture(team).id,
      kind: "arrived",
      method: "name",
      scanned_at: DateTime.utc_now()
    })

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities/#{activity.id}")

    assert has_element?(
             lv,
             ~s{#activity-panel-take-attendance[href="/teams/#{team.subdomain}/activities/#{activity.id}/take-attendance"]}
           )

    refute has_element?(lv, "#activity-actions", "Take attendance")

    assert has_element?(
             lv,
             ~s{#activity-send-attendance[href="/teams/#{team.subdomain}/activities/#{activity.id}/attendance"]}
           )
  end

  test "a team admin who is a member replies too, with member logins off", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = Repo.get_by!(App.Model.Member, team_id: team.id, email: user.email)
    activity = activity_fixture(team, %{started_at: hours_from_now(48)})
    attendance_fixture(activity, member, %{status: "requested"})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities/#{activity.id}")

    assert has_element?(lv, "#activity-reply-yes", "I'll be there")
    assert has_element?(lv, "#activity-panel-take-attendance")
  end

  describe "reminders (#444)" do
    setup %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture()

      App.Model.Member
      |> Repo.get_by!(team_id: team.id, email: user.email)
      |> Ecto.Changeset.change(name: "Alex Chen")
      |> Repo.update!()

      activity = activity_fixture(team, %{started_at: hours_from_now(72)})
      cameron = member_fixture(team, %{name: "Cameron Ruiz"})
      frankie = member_fixture(team, %{name: "Frankie Moore"})
      wren = member_fixture(team, %{name: "Wren Adams", email: nil})

      for m <- [cameron, frankie, wren],
          do: attendance_fixture(activity, m, %{status: "requested"})

      %{
        conn: log_in_user(conn, user),
        team: team,
        activity: activity,
        cameron: cameron,
        wren: wren
      }
    end

    test "Ask for a reply from the tab, and the batch note shows what went (#895)",
         %{conn: conn, team: team, activity: activity, cameron: cameron, wren: wren} do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")
      refute has_element?(lv, "#activity-send-reminders")
      refute has_element?(lv, "#activity-send-update")

      ids = for row <- Repo.all(App.Model.Attendance), do: to_string(row.member_id)

      lv
      |> form("#members-change-form", %{"member_ids" => ids, "change" => "ask"})
      |> render_submit()

      assert_patch(lv, ~p"/teams/#{team}/activities/#{activity.id}/members/ask")
      lv |> form("#ask-form") |> render_submit()
      assert_patch(lv, ~p"/teams/#{team}/activities/#{activity.id}/members")

      assert_received {:email, %{to: [{"Cameron Ruiz", _}]}}
      assert_received {:email, %{to: [{"Frankie Moore", _}]}}
      refute_received {:email, _}
      assert has_element?(lv, "#flash-info", "Asking 2 members.")
      assert has_element?(lv, "#members-batch", "2 sent")
      assert has_element?(lv, "#members-batch", "by Alex Chen · 0 replied since")
      refute has_element?(lv, ~s|#members-change-form input[name="member_ids[]"][checked]|)

      {:ok, lv, _html} =
        live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")

      assert has_element?(lv, "#activity-members th", "Asked")
      assert has_element?(lv, "#member-asked-#{cameron.id}", "Asked ")
      refute has_element?(lv, "#member-asked-#{wren.id}")
      refute has_element?(lv, "#member-row-#{cameron.id} td", "No reply ·")
    end

    test "a reminder waiting for its job shows as sending until the job is done",
         %{conn: conn, team: team, activity: activity, cameron: cameron} do
      reminder =
        Repo.insert!(%App.Model.Reminder{
          team_id: team.id,
          activity_id: activity.id,
          member_id: cameron.id,
          sent_at: DateTime.utc_now(),
          status: :queued
        })

      {:ok, lv, _html} =
        live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")

      assert has_element?(lv, "#members-batch", "1 sending")
      assert has_element?(lv, "#member-asked-#{cameron.id}", "Sending")

      reloads(lv, fn ->
        reminder |> Ecto.Changeset.change(status: :sent) |> Repo.update!()
        Activity.changed(activity)
      end)

      assert has_element?(lv, "#members-batch", "1 sent")
      assert has_element?(lv, "#member-asked-#{cameron.id}", "Asked ")
    end
  end

  describe "Add members (#564)" do
    setup %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture()
      %{conn: log_in_user(conn, user), team: team}
    end

    test "beside Members before the start, with nobody on it yet", %{conn: conn, team: team} do
      activity = activity_fixture(team, %{started_at: hours_from_now(48)})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")

      assert has_element?(
               lv,
               ~s{#activity-members .page-actions #members-add[href="/teams/#{team.subdomain}/activities/#{activity.id}/members/add"]},
               "Add members"
             )

      assert has_element?(lv, "#members-empty", "Nobody has signed up yet.")

      assert has_element?(
               lv,
               ~s{#activity-actions #activity-actions-add-members[href="/teams/#{team.subdomain}/activities/#{activity.id}/members/add"]},
               "Add members"
             )
    end

    test "after the start too, until it's published (#766)", %{conn: conn, team: team} do
      activity = activity_fixture(team, %{started_at: hours_from_now(-1)})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")
      assert has_element?(lv, "#members-add", "Add members")
      refute has_element?(lv, "#members-published")

      activity |> Ecto.Changeset.change(is_published: true) |> App.Repo.update!()
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")
      refute has_element?(lv, "#members-add")
      refute has_element?(lv, "#activity-actions-add-members")
      refute has_element?(lv, "#members-published")
    end

    test "a published activity says why instead", %{conn: conn, team: team} do
      activity = activity_fixture(team, %{started_at: hours_from_now(48), is_published: true})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")

      refute has_element?(lv, "#members-add")

      assert has_element?(
               lv,
               "#members-published",
               "Published, so nobody can be added. Select Unpublish activity on its page first."
             )
    end
  end

  defp hours_from_now(hours),
    do: DateTime.utc_now() |> DateTime.add(hours, :hour) |> DateTime.truncate(:second)

  defp row_ids(html) do
    html
    |> Floki.parse_document!()
    |> Floki.find("#activity-members tr")
    |> Enum.flat_map(&Floki.attribute(&1, "id"))
  end

  test "an activity short of Enough at says how many more, and lists its numbers (#447)",
       %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    starts = DateTime.utc_now() |> DateTime.add(2, :day) |> DateTime.truncate(:second)

    activity =
      team
      |> activity_fixture(%{started_at: starts, finished_at: DateTime.add(starts, 3, :hour)})
      |> Ecto.Changeset.change(enough_at: 3, full_at: 5)
      |> Repo.update!()

    for _ <- 1..2,
        do: attendance_fixture(activity, member_fixture(team), %{status: "attending"})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities/#{activity.id}")

    assert has_element?(
             lv,
             "#activity-panel-counts #activity-panel-need.badge-warning",
             "1 more needed"
           )

    assert has_element?(lv, "#activity-enough-at", "3")
    assert has_element?(lv, "#activity-full-at", "5")

    for _ <- 1..3,
        do: attendance_fixture(activity, member_fixture(team), %{status: "attending"})

    {:ok, lv, _html} =
      conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities/#{activity.id}")

    assert has_element?(lv, "#activity-panel-need", "Full")
    refute has_element?(lv, "#activity-panel-need.badge-warning")
  end

  describe "an activity deleted in D4H" do
    setup %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture()
      activity = activity_fixture(team, %{deleted_at: ~U[2026-10-05 06:00:00Z]})
      %{conn: log_in_user(conn, user), team: team, activity: activity}
    end

    test "says so and offers no actions", %{conn: conn, team: team, activity: activity} do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")

      assert has_element?(lv, "#deleted-in-d4h", "Deleted")
      refute has_element?(lv, "#activity-edit")
      refute has_element?(lv, "#activity-calendar")
      assert has_element?(lv, "#activity-actions #activity-d4h", "Open in D4H")
    end

    test "sends its D4H pages back to the activity", %{conn: conn, team: team, activity: activity} do
      activity_path = ~p"/teams/#{team}/activities/#{activity.id}"

      for page <- ["take-attendance", "attendance"] do
        assert {:error, {:live_redirect, %{to: ^activity_path}}} =
                 live(conn, "#{activity_path}/#{page}")
      end
    end
  end

  describe "for a member" do
    setup %{conn: conn} do
      %{team: team, member: member, user: user} = member_with_login_fixture()
      %{conn: log_in_user(conn, user), team: team, member: member}
    end

    test "a past activity: the facts and people a team admin sees, without the actions",
         %{conn: conn, team: team, member: member} do
      started = hours_from_now(-30)

      activity =
        activity_fixture(team, %{
          title: "Rope practice",
          started_at: started,
          tags: ["Primary Hours", "Rope"]
        })

      attendance_fixture(activity, member, %{started_at: started})
      other = member_fixture(team, %{name: "Casey Dhillon"})
      attendance_fixture(activity, other, %{started_at: started, duration_in_minutes: 90})

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")

      assert has_element?(lv, "h1", "Rope practice")
      assert has_element?(lv, "#activity-panel-counts", "2 attended")
      assert has_element?(lv, "#members-hours", "2h 30m in total")
      assert has_element?(lv, "#members-table", "Casey Dhillon")
      assert has_element?(lv, "#members-table", "1h 30m")
      refute has_element?(lv, "#activity-members th", "ID")
      refute has_element?(lv, "#members-table", other.ref_id)
      refute has_element?(lv, "#members-change-form")
      refute has_element?(lv, "#activity-members input[type=checkbox]")

      assert has_element?(
               lv,
               ~s{#member-row-#{other.id} a[href^="/teams/#{team.subdomain}/members/#{other.id}"]}
             )

      assert has_element?(lv, "dt", "Tax credit hours")

      # The tags and the map are on Overview.
      {:ok, overview, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}")
      assert has_element?(overview, "#activity-map circle")
      assert has_element?(overview, ".badge", "Rope")
      # Members and Equipment tabs; History is for team admins.
      assert has_element?(lv, ~s{nav[aria-label="Activity"] a}, "Equipment")
      refute has_element?(lv, ~s{nav[aria-label="Activity"] a}, "History")

      assert has_element?(
               lv,
               ~s{#activity-calendar[href="/teams/#{team.subdomain}/activities/#{activity.id}/calendar"]}
             )

      assert has_element?(lv, "#activity-actions #activity-d4h", "Open in D4H")
      refute has_element?(lv, "#activity-edit")
      refute has_element?(lv, "#activity-send-attendance")

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/equipment")
      assert has_element?(lv, "#activity-equipment")
      refute has_element?(lv, "#activity-equipment-add")
      refute has_element?(lv, "#activity-actions-add-equipment")
      refute has_element?(lv, "#activity-actions-add-members")
    end

    test "Take attendance shows from 2 hours before the start", %{conn: conn, team: team} do
      later =
        activity_fixture(team, %{started_at: hours_from_now(3), finished_at: hours_from_now(4)})

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{later.id}/members")
      refute has_element?(lv, "#activity-panel-take-attendance")

      soon =
        activity_fixture(team, %{started_at: hours_from_now(1), finished_at: hours_from_now(2)})

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{soon.id}/members")
      assert has_element?(lv, "#activity-panel-take-attendance")
    end

    test "a coming activity lists who signed up", %{conn: conn, team: team, member: member} do
      starts = hours_from_now(48)
      activity = activity_fixture(team, %{started_at: starts})
      attendance_fixture(activity, member, %{started_at: starts})

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")
      assert has_element?(lv, "#members-table #member-row-#{member.id}")
      refute has_element?(lv, "#members-add")
    end

    test "an invited member replies under the title; Change brings the buttons back",
         %{conn: conn, team: team, member: member} do
      team = team |> Ecto.Changeset.change(d4h_access_key: "team-key") |> Repo.update!()
      starts = hours_from_now(48)

      activity =
        activity_fixture(team, %{started_at: starts, finished_at: DateTime.add(starts, 3, :hour)})

      row = attendance_fixture(activity, member, %{status: "requested"})
      attendance_fixture(activity, member_fixture(team), %{status: "absent"})
      AttendanceStub.stub([row])

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")

      assert has_element?(
               lv,
               "#activity-panel-counts",
               "0 signed up · 1 can't make it · 1 no reply"
             )

      refute has_element?(lv, "#activity-panel-take-attendance")

      lv |> element("#activity-reply-yes") |> render_click()

      assert_received {:d4h_write, _id, %{"status" => "ATTENDING"}}
      assert has_element?(lv, "#activity-reply-state", "Signed up")
      assert has_element?(lv, "#activity-panel-counts", "1 signed up · 1 can't make it")
      assert has_element?(lv, "#members-table #member-row-#{member.id}")
      refute has_element?(lv, "#activity-reply-yes")

      assert has_element?(
               lv,
               ~s{#activity-reply-calendar[href="/teams/#{team.subdomain}/activities/#{activity.id}/calendar"]},
               "Add to calendar"
             )

      lv |> element("#activity-reply-change") |> render_click()
      lv |> element("#activity-reply-no") |> render_click()

      assert_received {:d4h_write, _id, %{"status" => "ABSENT"}}
      assert has_element?(lv, "#activity-reply-state", "Can't make it")
      refute has_element?(lv, "#activity-reply-calendar")
      assert has_element?(lv, "#activity-panel-counts", "0 signed up · 2 can't make it")
    end

    test "a member sees who was reminded, but no button", %{conn: conn, team: team} do
      activity = activity_fixture(team, %{started_at: hours_from_now(48)})
      other = member_fixture(team)
      attendance_fixture(activity, other, %{status: "requested"})

      Repo.insert!(%App.Model.Reminder{
        team_id: team.id,
        activity_id: activity.id,
        member_id: other.id,
        sent_at: DateTime.utc_now(),
        status: :failed
      })

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")

      assert has_element?(lv, "#members-batch", "0 sent")
      assert has_element?(lv, "#member-asked-#{other.id}", "Failed")
    end

    test "a member who isn't invited sees the counts alone", %{conn: conn, team: team} do
      activity = activity_fixture(team, %{started_at: hours_from_now(48)})
      attendance_fixture(activity, member_fixture(team), %{status: "requested"})

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")

      assert has_element?(lv, "#activity-panel-counts", "0 signed up · 1 no reply")
      refute has_element?(lv, "#activity-reply")
    end

    test "replies close at the start, and the counts use D4H's words",
         %{conn: conn, team: team, member: member} do
      started = hours_from_now(-1)
      activity = activity_fixture(team, %{started_at: started})
      attendance_fixture(activity, member, %{status: "requested", started_at: started})
      attendance_fixture(activity, member_fixture(team), %{started_at: started})

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")

      assert has_element?(lv, "#activity-panel-counts", "1 attended · 1 no reply")
      refute has_element?(lv, "#activity-reply")
    end

    test "Members: one table, by reply then name; the counts are the panel's",
         %{conn: conn, team: team, member: member} do
      activity = activity_fixture(team, %{started_at: hours_from_now(48)})
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      quinn = member_fixture(team, %{name: "Quinn Laval"})
      avery = member_fixture(team, %{name: "Avery Chen"})
      wren = member_fixture(team, %{name: "Wren Adams"})

      attendance_fixture(activity, quinn, %{
        status: "absent",
        replied_at: DateTime.add(now, -3, :day)
      })

      attendance_fixture(activity, avery, %{
        status: "attending",
        replied_at: DateTime.add(now, -2, :hour)
      })

      attendance_fixture(activity, member, %{
        status: "attending",
        replied_at: DateTime.add(now, -2, :day)
      })

      attendance_fixture(activity, wren, %{status: "requested"})
      # D4H allows a second row for one member; the one with a reply shows (#519).
      attendance_fixture(activity, member, %{status: "requested"})

      {:ok, lv, html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")

      assert row_ids(html) == Enum.map([avery, member, quinn, wren], &"member-row-#{&1.id}")
      # A tile per reply filters the table (#920); the panel's line stays.
      assert has_element?(lv, "#members-tile-signed-up", "2")

      assert has_element?(
               lv,
               "#activity-panel-counts",
               "2 signed up · 1 can't make it · 1 no reply"
             )

      assert has_element?(lv, "#members-table #member-row-#{quinn.id}")
      assert has_element?(lv, "#members-table #member-row-#{wren.id}")
      assert has_element?(lv, "#member-row-#{quinn.id} .marker-cant-make-it", "Can't make it")
      assert has_element?(lv, "#member-row-#{avery.id} .badge-primary", "New")
      refute has_element?(lv, "#member-row-#{member.id} .badge", "New")
      refute has_element?(lv, "#members-heading", "·")
      assert has_element?(lv, "#activity-members th", "Replied")
    end

    test "Members: a not-a-person member keeps its row and count, with its badge (#740)",
         %{conn: conn, team: team} do
      activity = activity_fixture(team, %{started_at: hours_from_now(48)})
      kiosk = member_fixture(team, %{name: "KIOSK SIGN-IN", not_a_person: true})
      away = member_fixture(team, %{name: "Quinn Laval"})
      today = Service.Period.today(DateTime.utc_now(), team.timezone)
      away_period_fixture(away, Date.add(today, -1), Date.add(today, 30))
      attendance_fixture(activity, kiosk, %{status: "absent"})
      attendance_fixture(activity, away, %{status: "attending"})

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")

      assert has_element?(lv, "#members-table #member-row-#{kiosk.id}")

      assert has_element?(
               lv,
               "#member-row-#{kiosk.id} #member-standing-#{kiosk.id}",
               "Not a person"
             )

      # Away is a team admin's record: a member sees nobody away (#440).
      refute has_element?(lv, "#member-standing-#{away.id}")
    end

    test "Members once it starts: D4H's words and each member's times",
         %{conn: conn, team: team, member: member} do
      started = hours_from_now(-3)

      activity =
        activity_fixture(team, %{
          started_at: started,
          finished_at: DateTime.add(started, 3, :hour)
        })

      late = member_fixture(team, %{name: "Morgan Singh"})
      away = member_fixture(team, %{name: "Quinn Laval"})
      attendance_fixture(activity, member, %{started_at: started})
      attendance_fixture(activity, late, %{started_at: DateTime.add(started, 1, :day)})
      attendance_fixture(activity, away, %{status: "absent"})

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")

      # One table by attendance (#766, #920), with no checkboxes for a member.
      assert has_element?(lv, "#activity-panel-counts", "2 attended · 1 absent")
      assert has_element?(lv, "#activity-members th", "Attendance")
      assert has_element?(lv, "#member-row-#{away.id} .marker-cant-make-it", "Absent")
      assert has_element?(lv, "#members-table #member-row-#{away.id}")
      refute has_element?(lv, "#activity-members th", "Replied")
      assert has_element?(lv, "#member-row-#{member.id} .marker-signed-up", "Attended")
      assert has_element?(lv, "#members-table #member-row-#{member.id}")
      refute has_element?(lv, "#activity-members input[type=checkbox]")

      start = Service.Format.time_short(started, team.timezone)
      assert has_element?(lv, "#member-row-#{member.id} td", start)

      next_day = DateTime.add(started, 1, :day)

      assert has_element?(
               lv,
               "#member-row-#{late.id} td",
               Service.Format.month_day_time(next_day, team.timezone)
             )

      assert has_element?(lv, "#activity-members th", "Hours")
      refute has_element?(lv, "#member-row-#{away.id} td", "false")
    end

    test "every activity D4H has, incidents too; a deleted one is a 404",
         %{conn: conn, team: team} do
      started = hours_from_now(-30)

      incident =
        activity_fixture(team, %{
          title: "Missing hiker",
          activity_kind: "incident",
          started_at: started
        })

      {:ok, _lv, html} = live(conn, ~p"/teams/#{team}/activities/#{incident.id}/members")
      assert html =~ "Missing hiker"

      deleted = activity_fixture(team, %{deleted_at: started})

      assert_raise Web.Status.NotFound, fn ->
        live(conn, ~p"/teams/#{team}/activities/#{deleted.id}/members")
      end

      assert_error_sent 404, fn ->
        get(conn, ~p"/teams/#{team}/activities/#{deleted.id}/calendar")
      end
    end

    test "Add to calendar is an .ics file of the activity", %{conn: conn, team: team} do
      activity = activity_fixture(team, %{title: "Rope practice", started_at: hours_from_now(48)})
      conn = get(conn, ~p"/teams/#{team}/activities/#{activity.id}/calendar")

      ics = response(conn, 200)
      assert ics =~ "SUMMARY:Rope practice"

      assert ics =~
               "URL:#{Web.Endpoint.url()}/teams/#{team.subdomain}/activities/#{activity.id}\r\n"

      assert [content_type] = get_resp_header(conn, "content-type")
      assert content_type =~ "text/calendar"
    end

    test "the list is the team admin's, without Add activity or the tabs",
         %{conn: conn, team: team} do
      activity_fixture(team, %{title: "Swiftwater course", started_at: hours_from_now(48)})
      activity_fixture(team, %{title: "Last week course", started_at: hours_from_now(-170)})

      activity_fixture(team, %{
        title: "Missing hiker",
        activity_kind: "incident",
        started_at: hours_from_now(-20),
        tags: ["Primary Hours", "Rope"]
      })

      {:ok, lv, html} = live(conn, ~p"/teams/#{team}/activities")

      assert html =~ "Swiftwater course"
      assert html =~ "Last week course"
      assert html =~ "Missing hiker"
      assert has_element?(lv, "#activity_collection .badge", "Rope")
      assert has_element?(lv, "select[name='values[status]']")
      refute has_element?(lv, ".tabs")
      refute has_element?(lv, "#activity-add")
      refute has_element?(lv, "#activity-save-report")
      assert has_element?(lv, "#side-nav-activities[aria-current=page]")
    end
  end

  describe "custom fields (#681)" do
    defp incident_with_fields(team) do
      cause =
        custom_field_fixture(team, %{
          d4h_custom_field_id: 420,
          title: "Primary Cause",
          field_type: "single_choice",
          options: [%{"id" => 1, "label" => "Lost"}]
        })

      notes =
        custom_field_fixture(team, %{d4h_custom_field_id: 896, title: "Notes", restricted: true})

      weather =
        custom_field_fixture(team, %{d4h_custom_field_id: 422, title: "Weather", required: true})

      _empty = custom_field_fixture(team, %{d4h_custom_field_id: 577, title: "ASE#"})

      activity =
        activity_fixture(team, %{
          activity_kind: "incident",
          custom_values: %{"420" => [1], "896" => "Team only"}
        })

      {activity, cause, notes, weather}
    end

    test "a team admin sees every field on the Fields tab, and the required ones left empty",
         %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture()
      {activity, _cause, _notes, _weather} = incident_with_fields(team)
      conn = log_in_user(conn, user)

      # Not in the sidebar (#705): a tab, counting the missing one from the finish.
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")
      refute has_element?(lv, "#activity-fields")
      refute has_element?(lv, "nav.tabs a[href$='/fields'] .badge")

      activity
      |> Ecto.Changeset.change(started_at: hours_from_now(-5), finished_at: hours_from_now(-1))
      |> Repo.update!()

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/members")
      assert has_element?(lv, "nav.tabs a[href$='/fields'] .badge", "1")
      assert has_element?(lv, "#activity-actions-change-fields[href$='/fields/edit']")

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/fields")
      assert has_element?(lv, "nav.tabs a[aria-current=page]", "Fields")

      assert has_element?(
               lv,
               "#activity-fields-missing-count",
               "1 of 1 needed to publish is empty."
             )

      assert has_element?(lv, "#activity-fields-missing #activity-fields-422", "Missing")
      assert has_element?(lv, "#activity-fields-filled #activity-fields-420", "Lost")
      assert has_element?(lv, "#activity-fields-896", "Team only")
      refute has_element?(lv, "#activity-fields-577")
      refute has_element?(lv, "#members-switch")

      assert has_element?(
               lv,
               ~s{#activity-fields-change[href="/teams/#{team.subdomain}/activities/#{activity.id}/fields/edit"]}
             )
    end

    test "Missing shows only on a draft incident, where it stops D4H publishing it",
         %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture()
      {activity, _cause, _notes, _weather} = incident_with_fields(team)
      published = activity |> Ecto.Changeset.change(is_published: true) |> Repo.update!()

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities/#{published.id}/fields")

      assert has_element?(lv, "#activity-fields-420", "Lost")
      refute has_element?(lv, "#activity-fields-422")
      refute has_element?(lv, "#activity-fields-missing-count")
      refute has_element?(lv, "nav.tabs .badge")
    end

    test "a member sees neither restricted fields nor what's missing", %{conn: conn} do
      %{team: team, user: user} = member_with_login_fixture()
      {activity, _cause, _notes, _weather} = incident_with_fields(team)

      {:ok, lv, _html} =
        conn |> log_in_user(user) |> live(~p"/teams/#{team}/activities/#{activity.id}/fields")

      assert has_element?(lv, "#activity-fields-420", "Lost")
      refute has_element?(lv, "#activity-fields-896")
      refute has_element?(lv, "#activity-fields-422")
      refute has_element?(lv, "#activity-fields-change")
      refute has_element?(lv, "#activity-actions-change-fields")
    end

    test "a bundle's fields show under its title, after the fields in none (#872)", %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture()
      kms = custom_field_bundle_fixture(team, %{d4h_bundle_id: 43, title: "KMS Data"})
      custom_field_fixture(team, %{d4h_custom_field_id: 1, title: "Agency"})
      custom_field_fixture(team, %{d4h_custom_field_id: 2, title: "Activity", bundle_id: kms.id})

      activity =
        activity_fixture(team, %{
          activity_kind: "incident",
          custom_values: %{"1" => "Police", "2" => "Climbing"}
        })

      conn = log_in_user(conn, user)

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/fields")
      assert has_element?(lv, "#activity-fields-filled #activity-fields-1", "Police")
      refute has_element?(lv, "#activity-fields-filled #activity-fields-2")
      assert has_element?(lv, "#activity-fields h2", "KMS Data")
      assert has_element?(lv, "#activity-fields-bundle-43 #activity-fields-2", "Climbing")

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/fields/edit")
      assert has_element?(lv, "#custom-fields-form #custom-field-bundle-43", "KMS Data")
      position = &(lv |> render() |> :binary.match(&1) |> elem(0))
      assert position.(~s(id="custom-field-1")) < position.(~s(id="custom-field-bundle-43"))
      assert position.(~s(id="custom-field-bundle-43")) < position.(~s(id="custom-field-2"))
    end

    test "with every field empty, a team admin gets the tab to fill one in", %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture()
      custom_field_fixture(team, %{d4h_custom_field_id: 577, title: "ASE#"})
      activity = activity_fixture(team, %{activity_kind: "incident", custom_values: %{}})
      exercise = activity_fixture(team, %{activity_kind: "exercise"})
      conn = log_in_user(conn, user)

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}/fields")
      assert has_element?(lv, "#activity-fields", "No fields filled in.")
      assert has_element?(lv, "#activity-fields-change")

      assert has_element?(
               lv,
               "#activity-fields-meanings[href='/teams/#{team.subdomain}/settings/fields']"
             )

      # No exercise fields at all.
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{exercise.id}/members")
      assert has_element?(lv, "nav.tabs", "Equipment")
      refute has_element?(lv, "nav.tabs a[href$='/fields']")
    end
  end

  describe "safety reports (#1154)" do
    setup do
      %{team: team, member: member, user: user} = member_with_login_fixture()
      team = team |> Ecto.Changeset.change(safety_reports_enabled: true) |> Repo.update!()
      activity = activity_fixture(team, %{started_at: hours_from_now(-30)})
      category = safety_report_category_fixture(team, %{title: "Near Miss"})

      report =
        safety_report_fixture(team, %{
          status: :waiting,
          d4h_safety_report_id: nil,
          member_id: member.id,
          activity_id: activity.id,
          d4h_category_id: category.d4h_category_id,
          starts_at: ~U[2026-10-30 23:20:00Z]
        })

      %{team: team, member: member, user: user, activity: activity, report: report}
    end

    test "a member gets Write a safety report, with the activity, and not its reports", c do
      {:ok, lv, _html} =
        build_conn()
        |> log_in_user(c.user)
        |> live(~p"/teams/#{c.team}/activities/#{c.activity.id}")

      assert has_element?(
               lv,
               "#activity-write-safety-report[href='/teams/#{c.team.subdomain}/safety-reports/new?activity=#{c.activity.id}']",
               "Write a safety report"
             )

      refute has_element?(lv, "#activity-safety-reports")
    end

    test "a team admin sees its reports, and nothing shows with the feature off", c do
      admin = logged_in_manager_fixture(c.team)
      conn = log_in_user(build_conn(), Repo.get_by!(App.Accounts.User, email: admin.email))

      {:ok, lv, _html} = live(conn, ~p"/teams/#{c.team}/activities/#{c.activity.id}")
      assert has_element?(lv, "#activity-safety-report-#{c.report.id}", "Near Miss, Oct 30, 2026")
      assert has_element?(lv, "#activity-safety-report-#{c.report.id}", "Waiting")
      assert has_element?(lv, "#activity-write-safety-report")

      c.team |> Ecto.Changeset.change(safety_reports_enabled: false) |> Repo.update!()
      {:ok, lv, _html} = live(conn, ~p"/teams/#{c.team}/activities/#{c.activity.id}")
      refute has_element?(lv, "#activity-safety-reports")
      refute has_element?(lv, "#activity-write-safety-report")
    end

    test "a coming activity has Write a safety report too, with When left empty", c do
      coming = activity_fixture(c.team, %{started_at: hours_from_now(30)})
      conn = log_in_user(build_conn(), c.user)

      {:ok, lv, _html} = live(conn, ~p"/teams/#{c.team}/activities/#{coming.id}")
      assert has_element?(lv, "#activity-write-safety-report")

      {:ok, lv, _html} = live(conn, ~p"/teams/#{c.team}/safety-reports/new?activity=#{coming.id}")
      assert has_element?(lv, "#report_activity_id-select option[value='#{coming.id}'][selected]")
      refute has_element?(lv, "input[name='report[starts_at_local]'][value]")
    end
  end

  describe "scans not sent" do
    setup %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture()
      activity = activity_fixture(team, %{title: "Rope practice"})
      %{conn: log_in_user(conn, user), team: team, activity: activity}
    end

    defp scan!(activity, member, kind \\ "arrived") do
      AttendanceScan.insert!(%AttendanceScan{
        team_id: activity.team_id,
        activity_id: activity.id,
        member_id: member.id,
        kind: kind,
        method: "name",
        scanned_at: DateTime.utc_now()
      })
    end

    test "the Dashboard, the page, and its Members tab say who is here", ctx do
      %{conn: conn, team: team, activity: activity} = ctx
      path = ~p"/teams/#{team}/activities/#{activity.id}"
      {:ok, lv, _html} = live(conn, path)
      assert has_element?(lv, "#activity-panel-counts", "0 attended")

      members = for _ <- 1..3, do: member_fixture(team)
      Enum.each(members, &scan!(activity, &1))

      send(lv.pid, :reload_activity)
      assert has_element?(lv, "#activity-panel-counts", "3 here now, not sent yet")

      {:ok, lv, _html} = live(conn, path <> "/members")
      assert has_element?(lv, "#members-empty", "3 here now, not sent yet.")

      attendance_fixture(activity, member_fixture(team), %{status: "requested"})
      {:ok, lv, _html} = live(conn, path <> "/members")
      assert has_element?(lv, "#members-tile-attended", "Marked attended")

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}")
      assert has_element?(lv, "#next-up-hint", "3 here now, not sent yet")
      refute has_element?(lv, "#next-up-hint", "attended")

      scan!(activity, hd(members), "left")
      {:ok, lv, _html} = live(conn, path)
      assert has_element?(lv, "#activity-panel-counts", "2 here now, 1 left, not sent yet")

      Activity.mark_attendance_sent(activity, DateTime.utc_now())
      {:ok, lv, _html} = live(conn, path)
      assert has_element?(lv, "#activity-panel-counts", "0 attended")
    end
  end
end
