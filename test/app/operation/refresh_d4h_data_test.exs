defmodule App.Operation.RefreshD4HDataTest do
  use App.DataCase

  import App.DataFixtures

  alias App.AccountsFixtures
  alias App.Adapter.D4H
  alias App.Adapter.FileStore
  alias App.DutyStub
  alias App.FileStoreOff
  alias App.Model.OffCallTime
  alias App.Model.SafetyReport
  alias App.Model.Team
  alias App.Operation.ChangeOffCallTime
  alias App.Operation.RefreshD4HData
  alias App.Operation.SetTeamFeature
  alias App.Operation.SyncD4HChanges

  test "a team without a key isn't refreshed" do
    assert RefreshD4HData.call(team_fixture()) == {:error, :no_key}
  end

  describe "save_logo/3" do
    setup do
      team = team_fixture()
      remove_stored_logo_on_exit(team)
      %{team: team}
    end

    @first ~U[2026-11-13 10:00:00.000000Z]
    @later ~U[2026-11-14 10:00:00.000000Z]

    defp stored(team), do: team |> Team.logo_key() |> FileStore.get()
    defp save(team, bytes, now), do: RefreshD4HData.save_logo(team, {:ok, bytes, "a.png"}, now)

    test "moves logo_at only when the bytes change", %{team: team} do
      assert {:ok, %{logo_at: @first} = team} = save(team, "logo one", @first)
      assert stored(team) == {:ok, "logo one"}

      assert {:ok, team} = save(team, "logo one", @later)
      assert Repo.reload!(team).logo_at == @first

      assert {:ok, team} = save(team, "logo two", @later)
      assert Repo.reload!(team).logo_at == @later
      assert stored(team) == {:ok, "logo two"}
    end

    test "puts back a logo the store lost", %{team: team} do
      {:ok, team} = save(team, "logo", @first)
      :ok = team |> Team.logo_key() |> FileStore.delete()

      assert {:ok, %{logo_at: @later}} = save(team, "logo", @later)
      assert stored(team) == {:ok, "logo"}
    end

    test "a logo removed in D4H goes from the store", %{team: team} do
      {:ok, team} = save(team, "logo", @first)

      assert {:ok, team} = RefreshD4HData.save_logo(team, :none, @later)

      assert Repo.reload!(team).logo_at == nil
      assert stored(team) == {:error, :not_found}
      refute Team.has_logo?(team)
    end

    test "a store that can't answer changes nothing", %{team: team} do
      {:ok, team} = save(team, "logo", @first)
      FileStoreOff.use_s3()
      Req.Test.stub(FileStore, &Plug.Conn.send_resp(&1, 403, ""))

      assert {:error, "S3 answered 403"} = save(team, "logo", @later)
      assert {:error, "S3 answered 403"} = save(team, "new logo", @later)
      assert {:error, "S3 answered 403"} = RefreshD4HData.save_logo(team, :none, @later)
      assert Repo.reload!(team).logo_at == @first
    end

    test "a store that takes no logo leaves logo_at", %{team: team} do
      {:ok, team} = save(team, "logo", @first)
      FileStoreOff.use_s3()

      Req.Test.stub(FileStore, fn conn ->
        Plug.Conn.send_resp(conn, if(conn.method == "GET", do: 200, else: 403), "logo")
      end)

      assert {:error, "S3 answered 403"} = save(team, "new logo", @later)
      assert Repo.reload!(team).logo_at == @first
    end
  end

  test "a full refresh saves the team's logo, and goes on when the store refuses it" do
    team = team_fixture(%{d4h_access_key: "key", d4h_team_id: 77})
    remove_stored_logo_on_exit(team)

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      cond do
        conn.request_path =~ ~r{/documents/11/download$} ->
          Plug.Conn.send_resp(conn, 200, "logo")

        conn.request_path =~ ~r{/documents$} and conn.params["target_resource_type"] == "Team" ->
          Req.Test.json(conn, %{"results" => [%{"id" => 11}], "totalSize" => 1, "page" => 0})

        true ->
          Req.Test.json(conn, %{"results" => [], "totalSize" => 0, "page" => 0})
      end
    end)

    assert {:ok, _team, _missed} = RefreshD4HData.call(team)
    assert Repo.reload!(team).logo_at
    assert stored(team) == {:ok, "logo"}

    FileStoreOff.use_s3()
    Req.Test.stub(FileStore, &Plug.Conn.send_resp(&1, 403, ""))
    assert {:ok, _team, _missed} = team |> Repo.reload!() |> RefreshD4HData.call()
  end

  # Nothing else copies them, so a team that moves or changes its time zone in D4H or
  # Records sees it the next morning (#1076). The names stay the team's own (#738).
  test "a full refresh copies the team's place and time zone, not its names" do
    team = team_fixture(%{d4h_access_key: "key", d4h_team_id: 77})

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      if conn.request_path =~ ~r{/teams/77$} do
        Req.Test.json(conn, %{
          "id" => 77,
          "title" => "Renamed SAR",
          "timezone" => "America/Toronto",
          "location" => %{"type" => "Point", "coordinates" => [-79.4, 43.7]}
        })
      else
        Req.Test.json(conn, %{"results" => [], "totalSize" => 0, "page" => 0})
      end
    end)

    assert {:ok, _team, _missed} = RefreshD4HData.call(team)
    assert %{timezone: "America/Toronto", lat: 43.7, lng: -79.4} = refreshed = Repo.reload!(team)
    assert refreshed.name == team.name
  end

  describe "safety reports (#841)" do
    # Every list empty but the safety report lists, which `lists` answers. Tells the test
    # each safety report request.
    defp stub_refresh(lists) do
      test = self()

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        if String.starts_with?(List.last(conn.path_info), "health-safety-") do
          send(test, {:safety, List.last(conn.path_info)})
          App.SafetyReportStub.answer(conn, lists)
        else
          rows = Map.get(lists, List.last(conn.path_info), [])
          Req.Test.json(conn, %{"results" => rows, "totalSize" => length(rows), "page" => 0})
        end
      end)
    end

    defp reports_team(attrs) do
      team = team_fixture(%{d4h_access_key: "key"})
      team |> Ecto.Changeset.change(attrs) |> Repo.update!()
    end

    test "counts what it adds and deletes that the syncs missed" do
      team = reports_team(safety_reports_enabled: true)
      group_fixture(team)
      safety_report_fixture(team)
      location_bookmark_fixture(team)
      activity = activity_fixture(team)
      item = equipment_item_fixture(team, %{d4h_equipment_id: 100, title: "GPS 1"})

      stub_refresh(%{
        "health-safety-reports" => [App.SafetyReportStub.report(5)],
        "equipment" => [%{"id" => 100, "ref" => "GPS 2", "type" => "EQUIPMENT"}],
        "exercises" => [App.RecordsStub.activity_json(900_001)]
      })

      assert {:ok, _team, missed} = RefreshD4HData.call(team)
      assert Repo.reload!(item).title == "GPS 2"
      assert %{groups_deleted: 1, safety_reports: 1, safety_reports_deleted: 1} = missed
      assert %{equipment: 1, equipment_deleted: 0, location_bookmarks_deleted: 1} = missed
      assert Repo.reload!(activity).deleted_at
      assert %{activities: 2, activities_deleted: 1} = missed
      assert %{members: 0, groups: 0, members_deleted: 0, tags: 0} = missed
    end

    test "a team with them off is never asked" do
      team = reports_team(safety_reports_enabled: false)
      stub_refresh(%{})

      assert {:ok, _team, _missed} = RefreshD4HData.call(team)
      refute_received {:safety, _list}
    end

    test "a Records team is asked, as a D4H team is" do
      team = reports_team(safety_reports_enabled: true, d4h_api_host: D4H.records_host())
      stub_refresh(%{"health-safety-reports" => [App.SafetyReportStub.report(5)]})

      assert {:ok, _team, _missed} = RefreshD4HData.call(team)

      for list <- ~w(health-safety-reports health-safety-categories health-safety-severities),
          do: assert_received({:safety, ^list})

      assert [%{d4h_safety_report_id: 5}] = SafetyReport.accepted(team)
    end

    test "asks every night while they're on, D4H's last no included" do
      team = reports_team(safety_reports_enabled: true, d4h_safety_reports: false)
      stub_refresh(%{"health-safety-reports" => [App.SafetyReportStub.report(5)]})

      assert {:ok, _team, _missed} = RefreshD4HData.call(team)
      assert_received {:safety, "health-safety-reports"}
      team = Repo.reload!(team)
      assert team.d4h_safety_reports
      assert [%{d4h_safety_report_id: 5}] = SafetyReport.accepted(team)
    end

    test "a no from only the categories or the severities keeps the reports and finishes" do
      for list <- ~w(health-safety-categories health-safety-severities) do
        team = reports_team(safety_reports_enabled: true)
        kept = safety_report_fixture(team)
        stub_refresh(%{list => 403})

        assert {:ok, team, _missed} = RefreshD4HData.call(team)
        refute Repo.reload!(team).d4h_safety_reports
        assert Repo.reload(kept)
        # The stages after it ran too: the heads are saved and the refresh time set.
        assert team.d4h_refreshed_at
      end
    end
  end

  describe "on call (#1267)" do
    defp stub_on_call(duties) do
      test = self()

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        conn = Plug.Conn.fetch_query_params(conn)

        if "duties" in conn.path_info do
          send(test, {:duties, conn.method, conn.query_params})
          duties.(conn)
        else
          # A read of no members keeps the ones the team has.
          Req.Test.json(conn, %{"results" => [], "totalSize" => 0, "page" => 0})
        end
      end)
    end

    defp key_team(attrs) do
      {fixture, change} = Keyword.split(attrs, [:d4h_api_host])
      team = fixture |> Map.new() |> Map.put(:d4h_access_key, "key") |> team_fixture()
      team |> Ecto.Changeset.change(change) |> Repo.update!()
    end

    defp refreshed(team) do
      assert {:ok, team, _missed} = RefreshD4HData.call(team)
      # Every stage ran, and the key still works.
      assert team.d4h_refreshed_at
      refute SyncD4HChanges.key_rejected?(team)
      Repo.reload!(team)
    end

    test "every D4H team is asked each night, with the page off too" do
      team = key_team(on_call_enabled: false)
      assert team.d4h_on_call == nil

      stub_on_call(&DutyStub.module_off/1)
      team = refreshed(team)
      assert team.d4h_on_call == false
      assert_received {:duties, "GET", %{"size" => "1"}}

      stub_on_call(&DutyStub.answer(&1, []))
      team = refreshed(team)
      assert team.d4h_on_call == true
      # One request finds out. With the page off, the times aren't read.
      assert_received {:duties, "GET", %{"size" => "1"}}
      refute_received {:duties, _method, _params}
    end

    test "any other no keeps the last answer, none included, and the next night asks again" do
      for answer <- [nil, true, false], on? <- [true, false] do
        team = key_team(on_call_enabled: on?, d4h_on_call: answer)
        stub_on_call(&DutyStub.no_right/1)
        team = refreshed(team)
        assert team.d4h_on_call == answer
        assert_received {:duties, "GET", _params}

        stub_on_call(&DutyStub.answer(&1, []))
        assert refreshed(team).d4h_on_call == true
      end
    end

    test "no answer for a team that doesn't show the page keeps the last one and refreshes the rest" do
      for {on?, answer} <- [{false, true}, {false, nil}, {true, false}, {true, nil}],
          no_answer <- [
            &Plug.Conn.send_resp(&1, 404, "Not found"),
            &Plug.Conn.send_resp(&1, 500, "Oops"),
            &Req.Test.transport_error(&1, :timeout)
          ] do
        team = key_team(on_call_enabled: on?, d4h_on_call: answer)
        stub_on_call(no_answer)
        assert refreshed(team).d4h_on_call == answer
        assert_received {:duties, "GET", _params}
      end
    end

    test "on call turned back on in D4H shows the page with its times read" do
      team = key_team(on_call_enabled: true, d4h_on_call: false)
      member = member_fixture(team)
      now = DateTime.utc_now(:second)
      duty = DutyStub.duty(1, member, now, DateTime.add(now, 1, :day))
      stub_on_call(&DutyStub.answer(&1, [duty]))
      assert refreshed(team).d4h_on_call == true
      assert [%{type: :off, starts_at: ^now, note: nil}] = Repo.all(OffCallTime)
    end

    test "with the page on, the night reads the times, even when the list's head hasn't moved" do
      team = key_team(on_call_enabled: true, d4h_on_call: true)
      member = member_fixture(team)
      now = DateTime.utc_now(:second)
      first = DutyStub.duty(1, member, now, DateTime.add(now, 1, :day))
      stub_on_call(&DutyStub.answer(&1, [first]))
      team = refreshed(team)
      assert [%{note: nil}] = Repo.all(OffCallTime)

      # Changed in the same second as the last look, so the head is the same.
      heads = SyncD4HChanges.previous_heads(team)
      stub_on_call(&DutyStub.answer(&1, [%{first | "notes" => "Skiing"}]))
      team = refreshed(team)
      assert SyncD4HChanges.previous_heads(team)["duties"] == heads["duties"]
      assert [%{note: "Skiing"}] = Repo.all(OffCallTime)
    end

    # A team whose member has an off call time D4H has, changed here while D4H was down.
    defp unsent_change do
      team = key_team(on_call_enabled: true, d4h_on_call: true)
      member = member_fixture(team)
      now = DateTime.utc_now(:second)
      at = &DateTime.add(now, &1, :hour)
      d4h = DutyStub.start([DutyStub.duty(1, member, at.(10), at.(12), %{"notes" => "Skiing"})])
      stub_on_call(&DutyStub.serve(d4h, &1))
      team = refreshed(team)
      [time] = Repo.all(OffCallTime)

      DutyStub.fail(d4h, :down)
      fields = %{starts_at: at.(9), ends_at: at.(12)}

      {:ok, _time} =
        ChangeOffCallTime.call(
          team,
          time.id,
          fields,
          :team_admin,
          AccountsFixtures.user_fixture()
        )

      DutyStub.fail(d4h, :none)
      DutyStub.requests(d4h)

      %{team: team, member: member, d4h: d4h, at: at}
    end

    defp assert_kept_and_sent(ctx) do
      assert [time] = OffCallTime.open_for_member(ctx.team, ctx.member, DateTime.utc_now())
      assert {time.starts_at, time.ends_at} == {ctx.at.(9), ctx.at.(12)}
      assert time.note == "Skiing"
      # Only the hour that was missing goes, beside the time with its note.
      assert DutyStub.hours(ctx.d4h, ctx.member) ==
               [{ctx.at.(9), ctx.at.(10)}, {ctx.at.(10), ctx.at.(12)}]

      assert [%{"type" => "OFF"}] = DutyStub.writes(ctx.d4h)
    end

    test "the night keeps a change here that D4H does not have yet, and sends it" do
      ctx = unsent_change()
      team = refreshed(ctx.team)
      assert_kept_and_sent(ctx)
      refreshed(team)
      assert DutyStub.writes(ctx.d4h) == []
    end

    test "the switch off and on keeps it too, and the next sync sends it" do
      ctx = unsent_change()
      user = AccountsFixtures.user_fixture()
      {:ok, team} = SetTeamFeature.call(ctx.team, :on_call, false, user)
      # Off, nothing is sent and nothing here goes.
      refreshed(team)
      assert DutyStub.writes(ctx.d4h) == []

      {:ok, team} = team |> Repo.reload!() |> SetTeamFeature.start_on_call(user)
      assert DutyStub.writes(ctx.d4h) == []
      assert {:ok, _team, _changed} = SyncD4HChanges.call(team)
      assert_kept_and_sent(ctx)
    end

    test "SAR Duty Records is never asked" do
      team = key_team(on_call_enabled: true, d4h_api_host: D4H.records_host())
      stub_on_call(&DutyStub.answer(&1, []))
      assert refreshed(team).d4h_on_call == nil
      refute_received {:duties, _method, _params}
    end
  end

  test "a key D4H rejects comes back as an error for a person to fix" do
    team = team_fixture(%{d4h_access_key: "expired-key"})
    Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 401, ""))

    assert RefreshD4HData.call(team) == {:error, {:key_rejected, 401}}

    assert RefreshD4HData.error_message(team, {:key_rejected, 401}) ==
             "D4H refused your access key (401). Save a new one in team settings."
  end
end
