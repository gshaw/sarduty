defmodule Web.ActivityLive.PublishTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.AttendanceScan
  alias App.Model.ChangeSet
  alias App.RecordsStub
  alias App.Repo

  setup %{conn: conn} do
    %{user: user, team: team} =
      user_with_team_fixture(%{team: %{d4h_access_key: "d4h_key", travel_enabled: true}})

    %{conn: log_in_user(conn, user), user: user, team: team}
  end

  defp stub(reply \\ fn _method, _path, _body -> {200, RecordsStub.activity_json(88)} end),
    do: RecordsStub.stub(reply)

  defp hours(n), do: DateTime.utc_now() |> DateTime.add(n, :hour) |> DateTime.truncate(:second)

  defp activity(team, attrs \\ %{}) do
    activity_fixture(
      team,
      Map.merge(
        %{
          d4h_activity_id: 88,
          title: "Overdue kayakers",
          activity_kind: "incident",
          custom_values: %{},
          started_at: hours(-5),
          finished_at: hours(-1)
        },
        attrs
      )
    )
  end

  defp open(conn, activity, tab \\ "") do
    team = Repo.preload(activity, :team).team
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/activities/#{activity.id}" <> tab)
    lv
  end

  defp first_action(lv),
    do: lv |> element("#activity-actions > li:first-child") |> render()

  for service <- [:d4h, :records] do
    test "a #{service} team publishes a finished draft after one confirm, then unpublishes it",
         %{conn: conn} = ctx do
      stub()

      %{conn: conn, team: team} =
        if unquote(service) == :records do
          %{user: user, team: team} = records_team_with_user_fixture(%{d4h_access_key: "sdr_key"})
          %{conn: log_in_user(build_conn(), user), team: team}
        else
          %{conn: conn, team: ctx.team}
        end

      activity = activity(team)
      lv = open(conn, activity)
      assert first_action(lv) =~ "Publish activity"
      refute has_element?(lv, "#activity-publish-dialog")

      lv |> element("#activity-publish") |> render_click()
      assert has_element?(lv, "#activity-publish-dialog h2", "Publish Overdue kayakers?")
      assert has_element?(lv, "#activity-publish-dialog .btn-primary", "Publish activity")
      refute_received {:records, "POST", _path, _body}

      render_hook(lv, "publish-confirmed", %{})
      render(lv)
      assert_received {:records, "POST", "/incidents/88/publish", %{"published" => true}}
      assert render(lv) =~ "Published Overdue kayakers."
      refute has_element?(lv, "#activity-publish-dialog")

      assert first_action(lv) =~ "Unpublish activity"
      refute has_element?(lv, "#activity-edit")
      refute has_element?(lv, "#activity-actions-change-fields")
      assert has_element?(lv, "#activity-tags-locked")

      lv |> element("#activity-unpublish") |> render_click()
      assert_received {:records, "POST", "/incidents/88/publish", %{"published" => false}}
      assert render(lv) =~ "Unpublished Overdue kayakers."
      assert first_action(lv) =~ "Publish activity"
      assert has_element?(lv, "#activity-edit")

      sets = ChangeSet |> Repo.all() |> Repo.preload(:rows)

      assert Enum.map(sets, &{&1.source, &1.activity_id}) ==
               List.duplicate({:edit, activity.id}, 2)

      history = conn |> open(activity, "/history") |> render()
      assert history =~ "Published"
      assert history =~ "No longer published"
    end
  end

  test "an empty needed field stops it, names it, and sends nothing", ctx do
    stub()

    custom_field_fixture(ctx.team, %{
      d4h_custom_field_id: 454,
      title: "Agency File #",
      required: true
    })

    lv = open(ctx.conn, activity(ctx.team))

    lv |> element("#activity-publish") |> render_click()
    dialog = "#activity-publish-missing"
    assert has_element?(lv, "#{dialog} h2", "Overdue kayakers needs 1 more field")
    assert has_element?(lv, dialog, "Agency File # is empty.")
    assert has_element?(lv, "#{dialog} a[href$='/fields/edit#custom-field-454']", "Change fields")
    refute has_element?(lv, "#{dialog} button[value=confirm]")

    # The server checks again, whatever the page sends.
    render_hook(lv, "publish-confirmed", %{})
    render(lv)
    assert has_element?(lv, dialog)
    refute_received {:records, "POST", _path, _body}

    render_hook(lv, "publish-cancel", %{})
    refute has_element?(lv, dialog)
  end

  test "a field emptied while the question is open stops it", ctx do
    stub()
    activity = activity(ctx.team)
    lv = open(ctx.conn, activity)
    lv |> element("#activity-publish") |> render_click()
    custom_field_fixture(ctx.team, %{title: "Region", required: true})

    render_hook(lv, "publish-confirmed", %{})
    render(lv)
    assert has_element?(lv, "#activity-publish-missing", "Region is empty.")
    refute has_element?(lv, "#activity-publish-dialog")
    refute_received {:records, "POST", _path, _body}
  end

  test "attendance not sent and travel not set are said first, with where to fix them", ctx do
    activity = activity(ctx.team)
    attendance_fixture(activity, member_fixture(ctx.team))
    lv = open(ctx.conn, activity)
    dialog = "#activity-publish-dialog"

    lv |> element("#activity-publish") |> render_click()
    assert has_element?(lv, "#{dialog} li", "1 of 1 attendance row has no travel set.")
    assert has_element?(lv, "#{dialog} a.btn-primary[href$='/travel']", "Set travel")

    assert has_element?(
             lv,
             "#{dialog} button[value=confirm]:not(.btn-primary)",
             "Publish activity"
           )

    render_hook(lv, "publish-cancel", %{})

    AttendanceScan.insert!(%AttendanceScan{
      team_id: ctx.team.id,
      activity_id: activity.id,
      member_id: member_fixture(ctx.team).id,
      kind: "arrived",
      method: "name",
      scanned_at: DateTime.utc_now()
    })

    lv |> element("#activity-publish") |> render_click()
    assert has_element?(lv, "#{dialog} li", "Attendance recorded for 1 member is not sent.")
    assert has_element?(lv, "#{dialog} a.btn-primary[href$='/attendance']", "Send attendance")
  end

  test "it says Publishing while it sends, with nothing to select twice", ctx do
    test = self()

    stub(fn _method, _path, _body ->
      send(test, {:sending, self()})
      receive do: (:answer -> {200, RecordsStub.activity_json(88)})
    end)

    lv = open(ctx.conn, activity(ctx.team))
    lv |> element("#activity-publish") |> render_click()

    html = render_hook(lv, "publish-confirmed", %{})
    assert html =~ "Publishing…"
    refute html =~ "activity-publish-dialog"
    refute html =~ ~s(id="activity-publish")

    assert_receive {:sending, sender}, 1000
    send(sender, :answer)
    assert render(lv) =~ "Published Overdue kayakers."
    refute has_element?(lv, "#activity-publishing")
    assert has_element?(lv, "#activity-unpublish")
  end

  test "any other refusal shows the service's own words", ctx do
    stub(fn
      "POST", "/incidents/88/publish", _body -> {409, %{"title" => "Ask your approver."}}
      _method, _path, _body -> {200, RecordsStub.activity_json(88)}
    end)

    activity = activity(ctx.team)
    lv = open(ctx.conn, activity)
    lv |> element("#activity-publish") |> render_click()
    render_hook(lv, "publish-confirmed", %{})

    assert render(lv) =~ "Ask your approver."
    refute Repo.reload!(activity).is_published
    assert has_element?(lv, "#activity-publish")
  end

  test "it shows from the finish, on every tab, for team admins only", ctx do
    under_way = activity(ctx.team, %{finished_at: hours(1)})
    refute ctx.conn |> open(under_way) |> has_element?("#activity-publish")

    done = activity(ctx.team, %{d4h_activity_id: 89})

    for tab <- ["/members", "/equipment", "/history"],
        do: assert(ctx.conn |> open(done, tab) |> has_element?("#activity-publish"))

    %{team: team, user: member} = member_with_login_fixture()
    activity = activity(team)
    lv = build_conn() |> log_in_user(member) |> open(activity)
    refute has_element?(lv, "#activity-publish")

    render_hook(lv, "publish-confirmed", %{})
    render(lv)
    refute Repo.reload!(activity).is_published
    assert Repo.all(ChangeSet) == []
  end

  test "publishing from the Members tab stays on it", ctx do
    stub()
    lv = open(ctx.conn, activity(ctx.team), "/members")
    lv |> element("#activity-publish") |> render_click()
    render_hook(lv, "publish-confirmed", %{})
    assert render(lv) =~ "Published Overdue kayakers."
    assert has_element?(lv, "#members-locked")
    assert has_element?(lv, "#activity-unpublish")
  end
end
