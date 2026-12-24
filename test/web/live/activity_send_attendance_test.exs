defmodule Web.ActivitySendAttendanceTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.AttendanceScan
  alias App.Model.NoShow
  alias App.Model.Team
  alias App.Repo

  # The Send attendance part of the Attendance page, with D4H stubbed. Mei was invited
  # and arrived, Lena walked in, and Sam signed up and didn't come.
  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture(%{team: %{d4h_access_key: "team-key"}})
    activity = activity_fixture(team)
    mei = member_fixture(team, %{name: "Mei Chen"})
    lena = member_fixture(team, %{name: "Lena Park"})
    sam = member_fixture(team, %{name: "Sam Ortiz"})

    for member <- [mei, lena], do: scan!(%{team: team, activity: activity}, member)

    %{
      conn: log_in_user(conn, user),
      user: user,
      team: team,
      activity: activity,
      mei: mei,
      lena: lena,
      sam: sam
    }
  end

  defp scan!(ctx, member, attrs \\ %{}) do
    %AttendanceScan{
      team_id: ctx.team.id,
      activity_id: ctx.activity.id,
      member_id: member.id,
      kind: "arrived",
      method: "name",
      scanned_at: DateTime.utc_now()
    }
    |> Map.merge(attrs)
    |> AttendanceScan.insert!()
  end

  defp row(ctx, id, member, status) do
    %{
      "id" => id,
      "activity" => %{"resourceType" => "Exercise", "id" => ctx.activity.d4h_activity_id},
      "member" => %{"resourceType" => "Member", "id" => member.d4h_member_id},
      "status" => status,
      "startsAt" => DateTime.to_iso8601(ctx.activity.started_at),
      "endsAt" => DateTime.to_iso8601(ctx.activity.finished_at),
      "duration" => 60
    }
  end

  # Answers reads like D4H and reports each write to the test. Mei was invited and Sam
  # signed up, unless `rows` says otherwise.
  defp stub_d4h(ctx, opts \\ []) do
    test_pid = self()
    published = Keyword.get(opts, :published, false)

    rows =
      Keyword.get(opts, :rows, [
        row(ctx, 501, ctx.mei, "REQUESTED"),
        row(ctx, 503, ctx.sam, "ATTENDING")
      ])

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      path = String.replace(conn.request_path, ~r{^/v3/team/\d+}, "")

      case {conn.method, path} do
        {"GET", "/exercises/" <> _} ->
          Req.Test.json(conn, %{"published" => published})

        {"GET", "/attendance"} ->
          Req.Test.json(conn, %{"results" => rows, "totalSize" => length(rows)})

        {method, path} ->
          json = Jason.decode!(body)
          send(test_pid, {:d4h_write, method, path, json})
          Req.Test.json(conn, written_row(ctx, json))
      end
    end)
  end

  defp written_row(ctx, json) do
    member = if json["memberId"] == ctx.lena.d4h_member_id, do: ctx.lena, else: ctx.mei
    row(ctx, 777, member, json["status"] || "ATTENDING")
  end

  defp open(ctx) do
    {:ok, lv, _html} =
      live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}/attendance")

    Req.Test.allow(App.Adapter.D4H, self(), lv.pid)
    lv
  end

  test "review lists each change, and send makes them in D4H", ctx do
    stub_d4h(ctx)
    lv = open(ctx)

    lv |> element("#review") |> render_click()
    refute Repo.reload!(ctx.activity).attendance_sent_at
    assert has_element?(lv, "#change-member-#{ctx.mei.id}", "Attended")
    assert has_element?(lv, "#change-member-#{ctx.lena.id}", "not signed up")
    assert has_element?(lv, "#change-member-#{ctx.sam.id}", "Absent")
    assert has_element?(lv, "#send", "Send 3 changes")

    lv |> form("#send-form") |> render_submit(%{"keys" => all_keys(ctx)})

    assert_received {:d4h_write, "PATCH", "/attendance/501", %{"status" => "ATTENDING"} = mei}
    assert mei["startsAt"] && mei["endsAt"]
    lena_id = ctx.lena.d4h_member_id
    assert_received {:d4h_write, "POST", "/attendance", %{"memberId" => ^lena_id}}
    assert_received {:d4h_write, "PATCH", "/attendance/503", %{"status" => "ABSENT"}}

    assert render(lv) =~ "3 attendance changes sent."
    assert Repo.reload!(ctx.activity).attendance_sent_at

    sam_id = ctx.sam.id
    assert [%NoShow{member_id: ^sam_id} = no_show] = NoShow.get_all(ctx.activity)
    assert has_element?(lv, "#no-show-#{no_show.id}", "Sam Ortiz")
  end

  test "a member who never replied is sent absent and is not a no-show", ctx do
    jo = member_fixture(ctx.team, %{name: "Jo Banks"})
    stub_d4h(ctx, rows: [row(ctx, 501, ctx.mei, "REQUESTED"), row(ctx, 504, jo, "REQUESTED")])
    lv = open(ctx)

    lv |> element("#review") |> render_click()
    assert has_element?(lv, "#change-member-#{jo.id}", "No reply, no scan.")
    assert has_element?(lv, "#select-member-#{jo.id}[checked]")

    lv |> form("#send-form") |> render_submit(%{"keys" => ["member-#{jo.id}"]})

    assert_received {:d4h_write, "PATCH", "/attendance/504", %{"status" => "ABSENT"}}
    assert NoShow.get_all(ctx.activity) == []
  end

  test "a no-show who arrives late and is sent attended is no longer a no-show", ctx do
    NoShow.record!(ctx.activity, ctx.sam)
    scan!(ctx, ctx.sam)
    stub_d4h(ctx, rows: [row(ctx, 503, ctx.sam, "ABSENT")])
    lv = open(ctx)

    lv |> element("#review") |> render_click()
    lv |> form("#send-form") |> render_submit(%{"keys" => ["member-#{ctx.sam.id}"]})

    assert_received {:d4h_write, "PATCH", "/attendance/503", %{"status" => "ATTENDING"}}
    assert NoShow.get_all(ctx.activity) == []
    refute has_element?(lv, "#no-shows")
  end

  test "a team admin marks a no-show followed up with what they heard, and can undo it",
       ctx do
    no_show = NoShow.record!(ctx.activity, ctx.sam)
    lv = open(ctx)

    lv
    |> form("#follow-up-form-#{no_show.id}", %{note: "  sick, told the trainer "})
    |> render_submit()

    assert %{note: "sick, told the trainer"} = followed = Repo.reload(no_show)
    assert followed.followed_up_at
    assert followed.followed_up_by_user_id == ctx.user.id
    assert has_element?(lv, "#followed-up-#{no_show.id}", "sick, told the trainer")
    assert has_element?(lv, "#followed-up-#{no_show.id}", "Followed up by #{ctx.user.email}")

    lv |> element("#undo-follow-up-#{no_show.id}") |> render_click()
    assert %{followed_up_at: nil, note: nil} = Repo.reload(no_show)
    assert has_element?(lv, "#follow-up-form-#{no_show.id}")
  end

  test "the note is optional", ctx do
    no_show = NoShow.record!(ctx.activity, ctx.sam)
    lv = open(ctx)

    lv |> form("#follow-up-form-#{no_show.id}", %{note: " "}) |> render_submit()
    assert %{note: nil, followed_up_at: %DateTime{}} = Repo.reload(no_show)
  end

  test "a team admin removes a member who wasn't a no-show", ctx do
    no_show = NoShow.record!(ctx.activity, ctx.sam)
    lv = open(ctx)

    assert lv |> element("#remove-no-show-#{no_show.id}") |> render() =~
             ~s(data-confirm-button="Remove")

    lv |> element("#remove-no-show-#{no_show.id}") |> render_click()
    refute Repo.reload(no_show)
    refute has_element?(lv, "#no-shows")
  end

  test "another team's no-show can't be changed or removed", ctx do
    other_team = team_fixture()
    other_activity = activity_fixture(other_team)
    other = NoShow.record!(other_activity, member_fixture(other_team))
    lv = open(ctx)

    render_submit(lv, "follow-up", %{"id" => other.id, "note" => "ok"})
    refute Repo.reload(other).followed_up_at
    render_click(lv, "remove-no-show", %{"id" => other.id})
    assert Repo.reload(other)
  end

  test "sending twice records a no-show once", ctx do
    assert NoShow.record!(ctx.activity, ctx.sam)
    NoShow.record!(ctx.activity, ctx.sam)
    assert length(NoShow.get_all(ctx.activity)) == 1
  end

  test "an unchecked change is not sent", ctx do
    stub_d4h(ctx)
    lv = open(ctx)
    lv |> element("#review") |> render_click()

    keys = ["member-#{ctx.mei.id}"]
    lv |> form("#send-form") |> render_change(%{"keys" => keys})
    assert has_element?(lv, "#send", "Send 1 change")
    lv |> form("#send-form") |> render_submit(%{"keys" => keys})

    assert_received {:d4h_write, "PATCH", "/attendance/501", _}
    refute_received {:d4h_write, _, _, _}
    # Unchecked is a team admin's choice, so the attendance counts as sent.
    assert Repo.reload!(ctx.activity).attendance_sent_at
  end

  test "with every change unchecked, Send sends none and clears Needs attention", ctx do
    stub_d4h(ctx)
    lv = open(ctx)
    lv |> element("#review") |> render_click()

    lv |> form("#send-form") |> render_change(%{"keys" => []})
    assert has_element?(lv, "#send:not([disabled])", "Send no changes")
    lv |> form("#send-form") |> render_submit(%{})

    refute_received {:d4h_write, _, _, _}
    assert render(lv) =~ "No changes sent."
    assert Repo.reload!(ctx.activity).attendance_sent_at
  end

  # Needs attention lists the activity until its attendance counts as sent (#475).
  test "a review with nothing to send counts the attendance as sent", ctx do
    stub_d4h(ctx,
      rows: [row(ctx, 501, ctx.mei, "ATTENDING"), row(ctx, 502, ctx.lena, "ATTENDING")]
    )

    lv = open(ctx)
    lv |> element("#review") |> render_click()

    assert has_element?(lv, "#change-member-#{ctx.mei.id}", "No change")
    assert has_element?(lv, "#send[disabled]")
    assert Repo.reload!(ctx.activity).attendance_sent_at
  end

  test "a send counts as of its review, so a scan since still waits", ctx do
    stub_d4h(ctx)
    lv = open(ctx)
    lv |> element("#review") |> render_click()

    walk_in = member_fixture(ctx.team, %{name: "Ava Singh"})

    scan = scan!(ctx, walk_in)

    lv |> form("#send-form") |> render_submit(%{"keys" => all_keys(ctx)})

    assert render(lv) =~ "3 attendance changes sent."
    assert DateTime.before?(Repo.reload!(ctx.activity).attendance_sent_at, scan.inserted_at)
  end

  test "a time on another day that came in since the review is reviewed before a send", ctx do
    stub_d4h(ctx)
    lv = open(ctx)
    lv |> element("#review") |> render_click()

    days_later = DateTime.add(ctx.activity.finished_at, 3, :day)
    scan!(ctx, ctx.mei, %{kind: "left", override_at: %{days_later | microsecond: {0, 6}}})

    keys = all_keys(ctx) -- ["member-#{ctx.lena.id}"]
    lv |> form("#send-form") |> render_submit(%{"keys" => keys})

    refute_received {:d4h_write, _, _, _}
    refute Repo.reload!(ctx.activity).attendance_sent_at
    assert render(lv) =~ "Times changed since you opened this review."
    assert has_element?(lv, "#change-member-#{ctx.mei.id}", "Not on a day of the activity.")
    assert has_element?(lv, "#select-member-#{ctx.mei.id}:not([checked])")
    assert has_element?(lv, "#select-member-#{ctx.lena.id}:not([checked])")
    assert has_element?(lv, "#select-member-#{ctx.sam.id}[checked]")

    lv |> form("#send-form") |> render_submit(%{"keys" => keys})
    assert_received {:d4h_write, "PATCH", "/attendance/501", %{"status" => "ATTENDING"}}
    assert render(lv) =~ "2 attendance changes sent."
  end

  test "a send without a review sends nothing", ctx do
    stub_d4h(ctx)
    lv = open(ctx)

    render_submit(lv, "send", %{"keys" => all_keys(ctx)})
    refute_received {:d4h_write, _, _, _}
  end

  test "a published activity can't be changed, and its scans still count as not sent", ctx do
    stub_d4h(ctx, published: true)
    lv = open(ctx)
    lv |> element("#review") |> render_click()

    assert has_element?(lv, "#published", "Select Unpublish activity on its page first.")
    refute has_element?(lv, "#send-form")
    refute Repo.reload!(ctx.activity).attendance_sent_at
  end

  test "a published activity's scans count as not sent when D4H has the same times", ctx do
    stub_d4h(ctx,
      published: true,
      rows: [row(ctx, 501, ctx.mei, "ATTENDING"), row(ctx, 502, ctx.lena, "ATTENDING")]
    )

    lv = open(ctx)
    lv |> element("#review") |> render_click()

    assert has_element?(lv, "#published")
    refute Repo.reload!(ctx.activity).attendance_sent_at
  end

  test "without a D4H access key, review says to save one", ctx do
    {:ok, _} = ctx.team.id |> Team.get!() |> Team.update(%{d4h_access_key: nil})
    lv = open(ctx)
    lv |> element("#review") |> render_click()
    assert render(lv) =~ "Save your team&#39;s access key"
  end

  test "when D4H can't be read, nothing is sent", ctx do
    Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 500, ""))
    lv = open(ctx)
    lv |> element("#review") |> render_click()

    assert render(lv) =~ "D4H did not answer."

    assert render(lv) =~ "Try again."
    refute has_element?(lv, "#send-form")
  end

  test "a refused write is listed", ctx do
    stub_d4h(ctx)
    lv = open(ctx)
    lv |> element("#review") |> render_click()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      path = String.replace(conn.request_path, ~r{^/v3/team/\d+}, "")

      case {conn.method, path} do
        {"GET", "/exercises/" <> _} -> Req.Test.json(conn, %{"published" => false})
        {"GET", "/attendance"} -> Req.Test.json(conn, %{"results" => [], "totalSize" => 0})
        _ -> conn |> Plug.Conn.put_status(403) |> Req.Test.json(%{"title" => "Not allowed"})
      end
    end)

    lv |> form("#send-form") |> render_submit(%{"keys" => all_keys(ctx)})

    assert has_element?(lv, "#failures", "Mei Chen")
    assert has_element?(lv, "#failures", "Not allowed")
    assert render(lv) =~ "2 attendance changes did not go through."
    refute Repo.reload!(ctx.activity).attendance_sent_at
  end

  test "when D4H cannot find the activity, review says it may have been deleted", ctx do
    Req.Test.stub(App.Adapter.D4H, fn conn ->
      conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{"title" => "Not Found"})
    end)

    lv = open(ctx)
    lv |> element("#review") |> render_click()

    assert render(lv) =~
             "It may have been deleted or changed. Not Found (404)"
  end

  test "a write D4H refuses with a 400 says the activity may have changed", ctx do
    stub_d4h(ctx)
    lv = open(ctx)
    lv |> element("#review") |> render_click()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      path = String.replace(conn.request_path, ~r{^/v3/team/\d+}, "")

      case {conn.method, path} do
        {"GET", "/exercises/" <> _} -> Req.Test.json(conn, %{"published" => false})
        {"GET", "/attendance"} -> Req.Test.json(conn, %{"results" => [], "totalSize" => 0})
        _ -> conn |> Plug.Conn.put_status(400) |> Req.Test.json(%{"title" => "Bad Request"})
      end
    end)

    lv |> form("#send-form") |> render_submit(%{"keys" => all_keys(ctx)})

    assert has_element?(
             lv,
             "#failures",
             "The activity may have been deleted or changed. D4H refused it: Bad Request (400)"
           )
  end

  defp all_keys(ctx), do: Enum.map([ctx.mei, ctx.lena, ctx.sam], &"member-#{&1.id}")
end
