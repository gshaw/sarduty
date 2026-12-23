defmodule App.Worker.SyncTeamChangesWorkerTest do
  use App.DataCase

  import App.AccountsFixtures, only: [user_fixture: 0]
  import App.DataFixtures

  alias App.Adapter.D4H
  alias App.DutyStub
  alias App.Model.Attendance
  alias App.Model.CustomField
  alias App.Model.D4HOffCallList
  alias App.Model.Event
  alias App.Model.LocationBookmark
  alias App.Model.MemberCard
  alias App.Model.OffCallTime
  alias App.Model.SafetyReport
  alias App.Model.Team
  alias App.Model.WhiteboardNote
  alias App.Operation.ChangeOffCallTime
  alias App.Operation.IssueEveryMemberCard
  alias App.Operation.MatchOffCall
  alias App.Operation.SyncD4HChanges
  alias App.Worker.SyncTeamChangesWorker

  @newest "2026-10-05T12:00:00Z"
  @lists ~w(members tags exercises events incidents attendance member-qualifications
            member-qualification-awards award-documents member-groups
            member-group-memberships equipment equipment-usages whiteboard
            location-bookmarks custom-fields)

  defp head(total, newest \\ @newest),
    do: %{"results" => [%{"updatedAt" => newest}], "totalSize" => total}

  # A team whose last look saw every list at 10 rows, newest change @newest.
  defp synced_team(attrs \\ %{}) do
    team = team_fixture(Map.merge(%{d4h_access_key: "team-key"}, attrs))
    {:ok, at, 0} = DateTime.from_iso8601(@newest)
    heads = Map.new(@lists, &{&1, %{total_size: 10, newest_updated_at: at}})
    SyncD4HChanges.save_heads(team, heads, DateTime.utc_now())
  end

  defp perform(team), do: SyncTeamChangesWorker.perform(%Oban.Job{args: %{"team_id" => team.id}})

  defp list_name(conn), do: conn.path_info |> List.last()

  test "when nothing changed, a sync makes the 16 list checks and reads the open years" do
    check_unchanged_sync(synced_team(), 19)
  end

  test "a SAR Duty Records team's sync makes the same checks, custom fields too (#1003)" do
    check_unchanged_sync(synced_team(%{d4h_api_host: D4H.records_host()}), 19)
  end

  # D4H answers every head unchanged and each open year's read empty, telling the test.
  defp stub_unchanged do
    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)
      send(test, {:d4h, list_name(conn), conn.query_params})

      if conn.query_params["starts_after"],
        do: Req.Test.json(conn, %{"results" => [], "totalSize" => 0}),
        else: Req.Test.json(conn, head(10))
    end)
  end

  defp check_unchanged_sync(team, request_count) do
    stub_unchanged()
    Phoenix.PubSub.subscribe(App.PubSub, "team_refresh")
    assert perform(team) == :ok

    requests = for _ <- 1..request_count, do: assert_receive({:d4h, _list, _params})
    open_years = for {:d4h, list, %{"starts_after" => _}} <- requests, do: list
    assert Enum.sort(open_years) == ~w(events exercises incidents)
    refute_received {:d4h, _, _}
    refute_received {:team_refreshed, _}
    assert Repo.reload(team).d4h_synced_at
    refute Event.get_last(:d4h_team_sync)
  end

  test "drops an attendance row D4H deleted, found through its activity" do
    team = synced_team()
    member = member_fixture(team)
    activity = activity_fixture(team)
    kept = attendance_fixture(activity, member, %{status: "attending"})
    deleted = attendance_fixture(activity, member)

    row = %{
      "id" => kept.d4h_attendance_id,
      "activity" => %{"resourceType" => "Exercise", "id" => activity.d4h_activity_id},
      "member" => %{"resourceType" => "Member", "id" => member.d4h_member_id},
      "startsAt" => "2026-10-05T10:00:00Z",
      "endsAt" => "2026-10-05T12:00:00Z",
      "duration" => 120,
      "status" => "ABSENT",
      "updatedAt" => "2026-10-06T09:00:00Z"
    }

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)
      params = conn.query_params

      cond do
        params["starts_after"] ->
          Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

        list_name(conn) != "attendance" ->
          Req.Test.json(conn, head(10))

        params["size"] == "1" ->
          Req.Test.json(conn, head(1, "2026-10-06T09:00:00Z"))

        params["activity_id"] ->
          Req.Test.json(conn, %{"results" => [row], "totalSize" => 1})

        params["sort"] == "updatedAt" ->
          Req.Test.json(conn, %{"results" => [row], "totalSize" => 1})
      end
    end)

    Phoenix.PubSub.subscribe(App.PubSub, "team_refresh")
    assert perform(team) == :ok

    kept = Repo.get(Attendance, kept.id)
    assert kept.status == "absent"
    # Changed in D4H before the activity starts, so that's when the member replied (#444).
    assert kept.replied_at == ~U[2026-10-06 09:00:00Z]
    refute Repo.get(Attendance, deleted.id)
    assert_received {:team_refreshed, _id}
  end

  test "marks an activity D4H deleted, by comparing the ids it lists" do
    team = synced_team()
    deleted = activity_fixture(team, %{activity_kind: "event"})
    kept = activity_fixture(team, %{activity_kind: "event"})

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)
      params = conn.query_params

      cond do
        params["starts_after"] ->
          Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

        list_name(conn) != "events" and params["size"] == "1" ->
          Req.Test.json(conn, head(10))

        list_name(conn) != "events" ->
          Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

        params["size"] == "1" ->
          Req.Test.json(conn, head(9))

        params["updated_after"] ->
          Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

        true ->
          Req.Test.json(conn, %{"results" => [%{"id" => kept.d4h_activity_id}], "totalSize" => 1})
      end
    end)

    assert perform(team) == :ok

    assert Repo.reload(deleted).deleted_at
    refute Repo.reload(kept).deleted_at
  end

  # D4H answers with `activity` tagged `tags` in the open years' read, every head unchanged.
  defp stub_open_year(team, activity, tags) do
    d4h_activity = %{
      "id" => activity.d4h_activity_id,
      "resourceType" => "Exercise",
      "owner" => %{"resourceType" => "Team", "id" => team.d4h_team_id},
      "reference" => activity.ref_id,
      "referenceDescription" => activity.title,
      "published" => true,
      "startsAt" => DateTime.to_iso8601(activity.started_at),
      "endsAt" => DateTime.to_iso8601(activity.finished_at),
      "address" => %{},
      "tags" => for(tag <- tags, do: %{"resourceType" => "Tag", "id" => tag.d4h_tag_id})
    }

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)

      case {list_name(conn), conn.query_params["starts_after"]} do
        {_list, nil} -> Req.Test.json(conn, head(10))
        {"exercises", _} -> Req.Test.json(conn, %{"results" => [d4h_activity], "totalSize" => 1})
        _other_kind -> Req.Test.json(conn, %{"results" => [], "totalSize" => 0})
      end
    end)
  end

  # Records serves custom fields in D4H's shape (#1003): the team's own, its
  # organisation's, and their values on each record.
  test "a SAR Duty Records team's moved fields head copies its fields, and the values arrive" do
    team = synced_team(%{d4h_api_host: D4H.records_host()})
    test = self()

    activity =
      activity_fixture(team, %{
        activity_kind: "incident",
        started_at: DateTime.utc_now(),
        custom_values: %{}
      })

    owner = %{"resourceType" => "Organisation", "id" => 2_000_000_000}

    fields = [
      %{
        "id" => 93,
        "owner" => owner,
        "targetResourceType" => "Incident",
        "title" => "Agency",
        "type" => "SINGLE_CHOICE",
        "restricted" => "UNRESTRICTED",
        "memberPrivacy" => "HIDDEN",
        "mandatory" => true,
        "ordering" => 0,
        "archivedAt" => nil,
        "options" => [%{"id" => 43, "label" => "Police", "ordering" => 0, "archivedAt" => nil}]
      },
      %{
        "id" => 94,
        "owner" => %{"resourceType" => "Team", "id" => team.d4h_team_id},
        "targetResourceType" => "Incident",
        "title" => "People helped",
        "type" => "NUMBER",
        "restricted" => "UNRESTRICTED",
        "memberPrivacy" => "HIDDEN",
        "mandatory" => false,
        "ordering" => 1,
        "archivedAt" => nil,
        "options" => []
      }
    ]

    incident = %{
      "id" => activity.d4h_activity_id,
      "resourceType" => "Incident",
      "owner" => %{"resourceType" => "Team", "id" => team.d4h_team_id},
      "reference" => activity.ref_id,
      "referenceDescription" => activity.title,
      "published" => false,
      "startsAt" => DateTime.to_iso8601(activity.started_at),
      "endsAt" => DateTime.to_iso8601(activity.finished_at),
      "address" => %{},
      "tags" => [],
      "customFieldValues" => [
        %{"customField" => %{"id" => 93, "type" => "SINGLE_CHOICE"}, "value" => [43]},
        %{"customField" => %{"id" => 94, "type" => "NUMBER"}, "value" => "3"}
      ]
    }

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)
      send(test, {:records, list_name(conn), conn.query_params["size"]})

      case {list_name(conn), conn.query_params} do
        {"custom-fields", %{"size" => "1"}} ->
          Req.Test.json(conn, head(2, "2026-10-06T09:00:00Z"))

        {"custom-fields", _params} ->
          Req.Test.json(conn, %{"results" => fields, "totalSize" => 2})

        {"resource-bundles", _params} ->
          Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

        {"incidents", %{"starts_after" => _}} ->
          Req.Test.json(conn, %{"results" => [incident], "totalSize" => 1})

        {_list, %{"starts_after" => _}} ->
          Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

        _head ->
          Req.Test.json(conn, head(10))
      end
    end)

    assert perform(team) == :ok
    assert_received {:records, "custom-fields", "1000"}

    assert [%{title: "Agency", owner_type: "Organisation", required: true}, helped] =
             CustomField.get_all(team.id, "incident")

    assert helped.title == "People helped"
    assert Repo.reload(activity).custom_values == %{"93" => [43], "94" => "3"}
  end

  test "a tag changed in D4H reaches an open year's activity, though no head moved (#358)" do
    team = synced_team()
    primary = tag_fixture(team, "Primary Hours")

    activity =
      activity_fixture(team, %{started_at: DateTime.utc_now(), tags: [], is_published: true})

    stub_open_year(team, activity, [primary])

    Phoenix.PubSub.subscribe(App.PubSub, "team_refresh")
    assert perform(team) == :ok

    assert Repo.reload(activity).tags == ["Primary Hours"]
    assert_received {:team_refreshed, _id}
  end

  test "skips a team whose full refresh is running" do
    team = synced_team()
    {:ok, team} = Team.update(team, %{d4h_refresh_result: "Members: 10/100 (10%)"})

    assert {:cancel, _} = perform(team)
  end

  test "a team synced over 2 minutes ago is stale, one without a key never is" do
    now = ~U[2026-10-06 12:00:00Z]
    team = %Team{d4h_team_id: 1, d4h_access_key: "key", d4h_synced_at: ~U[2026-10-06 11:57:00Z]}

    assert SyncTeamChangesWorker.stale?(team, now)
    refute SyncTeamChangesWorker.stale?(%{team | d4h_synced_at: ~U[2026-10-06 11:59:00Z]}, now)
    assert SyncTeamChangesWorker.stale?(%{team | d4h_synced_at: nil}, now)
    refute SyncTeamChangesWorker.stale?(%{team | d4h_access_key: nil}, now)
  end

  test "a rejected key stops the syncs until a new key or a refresh" do
    team = synced_team()
    Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 401, ""))

    assert {:cancel, _} = perform(team)
    team = Repo.reload(team)
    assert SyncD4HChanges.key_rejected?(team)

    assert %Event{team_id: team_id, data: %{"outcome" => "key_rejected", "status" => 401}} =
             Event.get_last(:d4h_team_sync)

    assert team_id == team.id
    refute SyncTeamChangesWorker.syncs?(team)
    refute SyncTeamChangesWorker.stale?(team, DateTime.add(DateTime.utc_now(), 1, :hour))

    team =
      SyncD4HChanges.save_heads(team, SyncD4HChanges.previous_heads(team), DateTime.utc_now())

    assert SyncTeamChangesWorker.syncs?(team)
  end

  test "a failing sync tells Honeybadger only after an hour, and once" do
    team = synced_team()
    start = ~U[2026-10-06 12:00:00Z]

    assert {team, false} = SyncD4HChanges.record_failure(team, start)
    assert {team, false} = SyncD4HChanges.record_failure(team, DateTime.add(start, 50, :minute))
    assert {team, true} = SyncD4HChanges.record_failure(team, DateTime.add(start, 60, :minute))
    assert {_team, false} = SyncD4HChanges.record_failure(team, DateTime.add(start, 70, :minute))
  end

  describe "the whiteboard (#515)" do
    defp note(id, text, updated_at),
      do: %{
        "id" => id,
        "text" => text,
        "important" => false,
        "owner" => %{"resourceType" => "Team", "id" => 1},
        "archivedAt" => "2030-01-01T08:00:00Z",
        "createdAt" => "2026-10-1#{id}T16:00:00Z",
        "updatedAt" => updated_at
      }

    # Every list unchanged but the whiteboard, whose stub answers.
    defp stub_whiteboard(whiteboard) do
      test = self()

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        conn = Plug.Conn.fetch_query_params(conn)

        cond do
          conn.query_params["starts_after"] ->
            Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

          list_name(conn) == "whiteboard" ->
            send(test, {:whiteboard, conn.query_params})
            whiteboard.(conn)

          true ->
            Req.Test.json(conn, head(10))
        end
      end)
    end

    test "a moved head reads every note and replaces the team's copy" do
      team = synced_team()
      newest = "2026-10-21T09:00:00Z"
      notes = [note(2, "Pager test Sunday.", newest), note(1, "Winter tires.", newest)]

      stub_whiteboard(fn conn ->
        if conn.query_params["size"] == "1",
          do: Req.Test.json(conn, %{"results" => [hd(notes)], "totalSize" => 2}),
          else: Req.Test.json(conn, %{"results" => notes, "totalSize" => 2})
      end)

      assert perform(team) == :ok
      assert_received {:whiteboard, %{"size" => "1", "sort" => "updatedAt"}}
      assert_received {:whiteboard, %{"size" => "1000", "sort" => "createdAt"}}

      texts = team |> WhiteboardNote.live(DateTime.utc_now()) |> Enum.map(& &1.text)
      assert texts == ["Pager test Sunday.", "Winter tires."]
      [kept | _] = WhiteboardNote.live(team, DateTime.utc_now())

      # The next sync sees the same head and reads nothing more.
      team = Repo.reload(team)
      assert perform(team) == :ok
      assert_received {:whiteboard, %{"size" => "1"}}
      refute_received {:whiteboard, _}

      # A note deleted in D4H lowers the total, and goes here too. The other keeps its id.
      stub_whiteboard(fn conn ->
        Req.Test.json(conn, %{"results" => [hd(notes)], "totalSize" => 1})
      end)

      assert perform(Repo.reload(team)) == :ok
      assert [%WhiteboardNote{id: id}] = WhiteboardNote.live(team, DateTime.utc_now())
      assert id == kept.id
    end

    test "a 403 turns the whiteboard off, never the key, and the sync stops asking" do
      team = synced_team()

      stub_whiteboard(fn conn ->
        conn
        |> Plug.Conn.put_status(403)
        |> Req.Test.json(%{
          "title" => "Forbidden",
          "detail" => "The required modules are not enabled for this context"
        })
      end)

      assert perform(team) == :ok
      team = Repo.reload(team)
      refute SyncD4HChanges.key_rejected?(team)
      refute team.d4h_whiteboard
      assert SyncTeamChangesWorker.syncs?(team)

      assert perform(team) == :ok
      assert_received {:whiteboard, _head}
      assert_received {:whiteboard, _read}
      refute_received {:whiteboard, _}
    end

    test "a team that turned the whiteboard off is never asked" do
      team = synced_team(%{whiteboard_enabled: false})
      stub_whiteboard(fn conn -> Req.Test.json(conn, head(10)) end)

      assert perform(team) == :ok
      refute_received {:whiteboard, _}
    end
  end

  describe "safety reports (#841)" do
    defp stub_safety_reports(lists) do
      test = self()

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        conn = Plug.Conn.fetch_query_params(conn)

        cond do
          conn.query_params["starts_after"] ->
            Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

          conn.query_params["target_resource_type"] == "HealthSafetyReport" ->
            App.SafetyReportStub.answer(conn, lists)

          String.starts_with?(list_name(conn), "health-safety-") ->
            send(test, {:safety, list_name(conn), conn.query_params})
            App.SafetyReportStub.answer(conn, lists)

          true ->
            Req.Test.json(conn, head(10))
        end
      end)
    end

    # A team with safety reports on, whose last look saw no reports.
    defp reports_team(attrs \\ %{}) do
      team =
        attrs
        |> synced_team()
        |> Ecto.Changeset.change(safety_reports_enabled: true)
        |> Repo.update!()

      heads = SyncD4HChanges.previous_heads(team)
      empty = %{total_size: 0, newest_updated_at: nil}

      SyncD4HChanges.save_heads(
        team,
        Map.put(heads, "health-safety-reports", empty),
        DateTime.utc_now()
      )
    end

    test "a moved head copies the reports" do
      team = reports_team()
      report = App.SafetyReportStub.report(5)
      stub_safety_reports(%{"health-safety-reports" => [report]})

      assert perform(team) == :ok
      assert_received {:safety, "health-safety-reports", %{"size" => "1"}}
      assert [%SafetyReport{d4h_safety_report_id: 5}] = SafetyReport.accepted(team)
    end

    test "D4H's 403 on a team with no reports turns them off, never the key" do
      team = reports_team()
      stub_safety_reports(%{"health-safety-reports" => 403})

      assert {:ok, _team, _changed} = SyncD4HChanges.call(team)
      team = Repo.reload(team)
      refute team.d4h_safety_reports
      refute SyncD4HChanges.key_rejected?(team)

      # D4H said no, so the sync stops asking until the night's refresh.
      flush_safety()
      assert {:ok, _team, _changed} = SyncD4HChanges.call(team)
      refute_received {:safety, _list, _params}
    end

    test "a team that hasn't turned them on is never asked" do
      stub_safety_reports(%{})
      assert perform(synced_team()) == :ok
      refute_received {:safety, _list, _params}
    end

    # SAR Duty Records serves D4H's reports (sarduty-records, #841), so a Records team's
    # moved head copies them as a D4H team's does.
    test "a Records team's moved head copies the reports, as a D4H team's does" do
      team = reports_team(%{d4h_api_host: D4H.records_host()})
      stub_safety_reports(%{"health-safety-reports" => [App.SafetyReportStub.report(5)]})

      assert perform(team) == :ok
      assert_received {:safety, "health-safety-reports", %{"size" => "1"}}
      assert [%SafetyReport{d4h_safety_report_id: 5}] = SafetyReport.accepted(team)
    end

    defp flush_safety do
      receive do
        {:safety, _list, _params} -> flush_safety()
      after
        0 -> :ok
      end
    end
  end

  describe "off call times (#1267)" do
    defp on_call_team(attrs \\ %{}) do
      team =
        attrs
        |> synced_team()
        |> Ecto.Changeset.change(on_call_enabled: true, d4h_on_call: true)
        |> Repo.update!()

      empty = %{total_size: 0, newest_updated_at: nil}
      heads = team |> SyncD4HChanges.previous_heads() |> Map.put("duties", empty)
      SyncD4HChanges.save_heads(team, heads, DateTime.utc_now())
    end

    defp stub_duties(duties, members \\ nil) do
      test = self()

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        conn = Plug.Conn.fetch_query_params(conn)

        cond do
          conn.query_params["starts_after"] ->
            Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

          "duties" in conn.path_info ->
            send(test, {:duties, conn.query_params})
            duties.(conn)

          list_name(conn) == "members" and members != nil ->
            Req.Test.json(conn, %{"results" => members, "totalSize" => length(members)})

          # The other lists a new member has the sync read again.
          conn.query_params["size"] == "1000" ->
            Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

          true ->
            Req.Test.json(conn, head(10))
        end
      end)
    end

    defp in_hours(hours), do: :second |> DateTime.utc_now() |> DateTime.add(hours, :hour)

    defp times(team) do
      OffCallTime
      |> where([t], t.team_id == ^team.id and is_nil(t.removed_at))
      |> order_by([t], asc: t.starts_at, asc: t.id)
      |> Repo.all()
    end

    test "a moved head adds, changes, and deletes times, and keeps the ones that ended" do
      team = on_call_team()
      member = member_fixture(team)
      ended = off_call_time_fixture(member, %{ends_at: in_hours(-2)})
      one = off_call_time_fixture(member, %{starts_at: in_hours(1), note: "Old note"})
      two = off_call_time_fixture(member, %{starts_at: in_hours(48), ends_at: in_hours(50)})
      d4h_off_call_list_fixture(member, [one, two])
      other_team = off_call_time_fixture(member_fixture(on_call_team()))

      starts_at = in_hours(2)

      changed =
        DutyStub.duty(2, member, starts_at, in_hours(5), %{"notes" => " Family dinner "})

      added =
        DutyStub.duty(4, member, in_hours(24), in_hours(30), %{
          "type" => "ON",
          "parent" => %{"id" => 4, "resourceType" => "Duty"}
        })

      no_length = DutyStub.duty(5, member, in_hours(60), in_hours(60))
      stranger = DutyStub.duty(6, %{member | d4h_member_id: 999_999}, in_hours(1), in_hours(2))
      rows = [changed, added, no_length, stranger]

      stub_duties(&DutyStub.answer(&1, rows))
      assert perform(team) == :ok

      assert_received {:duties, %{"size" => "1", "sort" => "updatedAt"} = asked}
      refute asked["after"]
      assert_received {:duties, %{"size" => "1000", "after" => _now} = asked}
      refute asked["member_id"]
      # Only the member who differs is read on their own.
      member_id = to_string(member.d4h_member_id)
      assert_received {:duties, %{"member_id" => ^member_id}}

      assert [^ended, one_now, four] = times(team)
      assert %{type: :off, starts_at: ^starts_at, note: "Family dinner"} = one_now
      assert one_now.id == one.id
      assert %{type: :on, note: nil, d4h_repeat_id: 4} = four
      assert four.member_id == member.id
      assert Repo.reload!(other_team)

      assert perform(Repo.reload!(team)) == :ok
      assert_received {:duties, %{"size" => "1"}}
      refute_received {:duties, _}
      assert times(team) == [ended, one_now, four]
    end

    test "a member's first sync brings in the times D4H had for them" do
      team = on_call_team()

      # The members' head moves, with one member the copy lacks. The times' doesn't.
      json =
        App.RecordsStub.member_json(70, %{
          "permission" => 2,
          "defaultDuty" => "OFF",
          "updatedAt" => @newest
        })

      row = DutyStub.duty(7, %App.Model.Member{d4h_member_id: 70}, in_hours(1), in_hours(2))

      heads =
        team
        |> SyncD4HChanges.previous_heads()
        |> Map.put("duties", %{total_size: 1, newest_updated_at: ~U[2026-12-20 09:00:00.000Z]})

      team = SyncD4HChanges.save_heads(team, heads, DateTime.utc_now())
      stub_duties(&DutyStub.answer(&1, [row]), [json])

      assert perform(team) == :ok
      assert [%{type: :off} = time] = times(team)
      assert %{d4h_member_id: 70, starts_off_call: true} = Repo.preload(time, :member).member
    end

    test "D4H turning on call off stops the copy, never the key, and the sync stops asking" do
      team = on_call_team()
      kept = off_call_time_fixture(member_fixture(team))
      stub_duties(&DutyStub.module_off/1)

      assert perform(team) == :ok
      team = Repo.reload!(team)
      assert team.d4h_on_call == false
      refute SyncD4HChanges.key_rejected?(team)
      assert Repo.reload!(kept)

      assert perform(team) == :ok
      assert_received {:duties, _head}
      assert_received {:duties, _read}
      refute_received {:duties, _}
    end

    # The hours D4H has for the member and the ones here, from the start of this hour.
    defp hours(time, from),
      do: {DateTime.diff(time.starts_at, from, :hour), DateTime.diff(time.ends_at, from, :hour)}

    # A team whose member has 10:00 to 12:00 here and in D4H, `from` being midnight.
    defp in_d4h do
      team = on_call_team()
      member = member_fixture(team)
      from = in_hours(24)
      at = &DateTime.add(from, &1, :hour)
      d4h = DutyStub.start([DutyStub.duty(1, member, at.(10), at.(12))])
      stub_duties(&DutyStub.serve(d4h, &1))
      assert perform(team) == :ok
      [time] = times(team)
      DutyStub.requests(d4h)

      %{
        team: team,
        member: member,
        d4h: d4h,
        from: from,
        at: at,
        time: time,
        user: user_fixture()
      }
    end

    defp change_here(ctx, fields) do
      team = Repo.reload!(ctx.team)

      assert {:ok, _time} =
               ChangeOffCallTime.call(team, ctx.time.id, fields, :team_admin, ctx.user)
    end

    defp move(ctx), do: change_here(ctx, %{starts_at: ctx.at.(11), ends_at: ctx.at.(13)})

    # What a sync sends, as D4H's type and hours.
    defp sync(ctx) do
      assert ctx.team |> Repo.reload!() |> perform() == :ok
      sent(ctx)
    end

    defp sent(ctx) do
      for json <- DutyStub.writes(ctx.d4h) do
        {:ok, starts_at, 0} = DateTime.from_iso8601(json["startsAt"])
        {:ok, ends_at, 0} = DateTime.from_iso8601(json["endsAt"])
        {json["type"], hours(%{starts_at: starts_at, ends_at: ends_at}, ctx.from)}
      end
    end

    defp here(ctx), do: ctx.team |> times() |> Enum.map(&hours(&1, ctx.from))

    defp there(ctx) do
      for {starts_at, ends_at} <- DutyStub.hours(ctx.d4h, ctx.member),
          do: hours(%{starts_at: starts_at, ends_at: ends_at}, ctx.from)
    end

    defp waits?(ctx) do
      team = Repo.reload!(ctx.team)
      now = DateTime.utc_now()
      times = OffCallTime.open_for_member(team, ctx.member, now)
      last = D4HOffCallList.for_member(team, ctx.member)
      waiting = MatchOffCall.waiting(team, ctx.member, times, [], last, now)
      MapSet.size(waiting.times) > 0 or waiting.still != []
    end

    test "a time moved with D4H going down after the first of its two writes is finished later" do
      ctx = in_d4h()
      DutyStub.fail(ctx.d4h, {:writes, 1})
      move(ctx)
      # Off call first, then on call again. The second got no answer.
      assert sent(ctx) == [{"OFF", {12, 13}}, {"ON", {10, 11}}]
      assert here(ctx) == [{11, 13}]
      assert there(ctx) == [{10, 13}]
      assert waits?(ctx)

      # This sync reads the first, and fails to send the second again.
      DutyStub.fail(ctx.d4h, {:writes, 0})
      assert sync(ctx) == [{"ON", {10, 11}}]
      assert here(ctx) == [{11, 13}]

      # D4H's list has not moved since.
      DutyStub.fail(ctx.d4h, :none)
      assert sync(ctx) == [{"ON", {10, 11}}]
      assert here(ctx) == [{11, 13}]
      assert there(ctx) == [{11, 13}]
      refute waits?(ctx)
      assert sync(ctx) == []
      assert here(ctx) == [{11, 13}]
    end

    test "a time moved with D4H making the first write and never answering is finished later" do
      ctx = in_d4h()
      DutyStub.fail(ctx.d4h, {:no_answer, 0})
      move(ctx)
      assert sent(ctx) == [{"OFF", {12, 13}}]
      assert there(ctx) == [{10, 13}]
      assert waits?(ctx)

      DutyStub.fail(ctx.d4h, {:writes, 0})
      assert sync(ctx) == [{"ON", {10, 11}}]
      assert here(ctx) == [{11, 13}]

      DutyStub.fail(ctx.d4h, :none)
      assert sync(ctx) == [{"ON", {10, 11}}]
      assert here(ctx) == [{11, 13}]
      assert there(ctx) == [{11, 13}]
      assert sync(ctx) == []
    end

    test "a time moved with only the last answer lost has nothing left to send" do
      ctx = in_d4h()
      DutyStub.fail(ctx.d4h, {:no_answer, 1})
      move(ctx)
      assert there(ctx) == [{11, 13}]
      assert waits?(ctx)
      DutyStub.writes(ctx.d4h)

      DutyStub.fail(ctx.d4h, :none)
      assert sync(ctx) == []
      assert here(ctx) == [{11, 13}]
      refute waits?(ctx)
    end

    test "a note changed here, then in D4H with the same hours, is D4H's after the next sync" do
      ctx = in_d4h()
      change_here(ctx, %{note: "Skiing"})
      assert sync(ctx) == []
      assert [%{note: "Skiing"}] = times(ctx.team)

      later = DateTime.utc_now() |> DateTime.add(1, :minute) |> DateTime.to_iso8601()

      DutyStub.change(ctx.d4h, fn [row] ->
        [%{row | "notes" => "At the cabin", "updatedAt" => later}]
      end)

      assert sync(ctx) == []
      assert [%{note: "At the cabin"}] = times(ctx.team)
      assert there(ctx) == [{10, 12}]
    end

    test "a key that can't read them changes nothing, and the sync goes on" do
      team = on_call_team()
      kept = off_call_time_fixture(member_fixture(team))
      stub_duties(&DutyStub.no_right/1)

      for _ <- 1..2, do: assert(team |> Repo.reload!() |> perform() == :ok)

      team = Repo.reload!(team)
      assert team.d4h_on_call
      refute SyncD4HChanges.key_rejected?(team)
      assert Repo.reload!(kept)

      # One read for the head that moved. After that, only the head is asked.
      assert_received {:duties, %{"size" => "1"}}
      assert_received {:duties, %{"size" => "1000"}}
      assert_received {:duties, %{"size" => "1"}}
      refute_received {:duties, _}

      # On call turned off in D4H next is still seen.
      stub_duties(&DutyStub.module_off/1)
      assert perform(team) == :ok
      assert Repo.reload!(team).d4h_on_call == false
    end

    test "a team D4H gets no copy for is never asked, one on SAR Duty Records included" do
      records = %{d4h_api_host: D4H.records_host()}

      for {attrs, change} <- [
            {%{}, on_call_enabled: false, d4h_on_call: true},
            {%{}, on_call_enabled: true, d4h_on_call: false},
            {%{}, on_call_enabled: true, d4h_on_call: nil},
            {records, on_call_enabled: true, d4h_on_call: nil}
          ] do
        team = attrs |> synced_team() |> Ecto.Changeset.change(change) |> Repo.update!()
        stub_duties(&DutyStub.answer(&1, []))

        assert perform(team) == :ok
        refute_received {:duties, _}
      end
    end

    test "turning the page off reads nothing" do
      team = on_call_team() |> Ecto.Changeset.change(on_call_enabled: false) |> Repo.update!()
      kept = off_call_time_fixture(member_fixture(team))
      stub_duties(&DutyStub.answer(&1, []))

      assert perform(team) == :ok
      refute_received {:duties, _}
      assert Repo.reload!(kept)
    end
  end

  describe "location bookmarks (#614)" do
    defp location_bookmark(id, title, archived_at),
      do: %{
        "id" => id,
        "title" => title,
        "address" => %{"street" => "#{id} Main St", "town" => "Surrey"},
        "location" => %{"type" => "Point", "coordinates" => [-122.8, 49.1]},
        "owner" => %{"resourceType" => "Team", "id" => 1},
        "archivedAt" => archived_at,
        "updatedAt" => "2026-10-21T09:00:00Z"
      }

    test "a moved head reads the team's own bookmarks and keeps the live ones" do
      team = synced_team()
      test = self()

      bookmarks = [
        location_bookmark(1, "Office", nil),
        location_bookmark(2, "Old base", "2026-01-01T00:00:00Z")
      ]

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        conn = Plug.Conn.fetch_query_params(conn)

        cond do
          conn.query_params["starts_after"] ->
            Req.Test.json(conn, %{"results" => [], "totalSize" => 0})

          list_name(conn) == "location-bookmarks" ->
            send(test, {:bookmarks, conn.query_params})
            Req.Test.json(conn, %{"results" => bookmarks, "totalSize" => 2})

          true ->
            Req.Test.json(conn, head(10))
        end
      end)

      assert perform(team) == :ok
      assert_received {:bookmarks, %{"size" => "1", "exclude_org_data" => "true"}}
      assert_received {:bookmarks, %{"size" => "1000", "exclude_org_data" => "true"}}

      assert [%LocationBookmark{title: "Office", address: "1 Main St, Surrey"} = b] =
               LocationBookmark.get_all(team)

      assert b.coordinate == "49.10000,-122.80000"
    end
  end

  test "while Every member gets a card is on, a sync that changed something gives new members theirs (#893)" do
    team = synced_team(%{every_member_card: true})
    riley = member_fixture(team, %{name: "Riley Okafor", email: "riley@example.com"})
    leaving = member_fixture(team, %{name: "Lee Retiring"})
    leavers = group_fixture(team)
    team |> Ecto.Changeset.change(retiring_d4h_group_id: leavers.d4h_group_id) |> Repo.update!()
    group_member_fixture(leavers, leaving)

    # Only the whiteboard moved.
    stub_whiteboard(&Req.Test.json(&1, %{"results" => [], "totalSize" => 0}))
    assert perform(Repo.reload!(team)) == :ok

    assert %MemberCard{email_status: :sent} = MemberCard.find_current(team, riley)
    assert_received {:email, %{to: [{"Riley Okafor", "riley@example.com"}]}}
    assert MemberCard.find_current(team, leaving) == nil

    # The next finds nobody new, and with the switch off nobody gets one.
    assert team |> Repo.reload!() |> IssueEveryMemberCard.call(DateTime.utc_now()) == 0
    off = team |> Ecto.Changeset.change(every_member_card: false) |> Repo.update!()
    member_fixture(team)
    assert IssueEveryMemberCard.call(off, DateTime.utc_now()) == 0
  end
end
