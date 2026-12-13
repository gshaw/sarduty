defmodule App.Operation.RefreshD4HDataTest do
  use App.DataCase

  import App.DataFixtures

  alias App.Adapter.D4H
  alias App.Model.SafetyReport
  alias App.Model.Team
  alias App.Operation.RefreshD4HData

  test "a team without a key isn't refreshed" do
    assert RefreshD4HData.call(team_fixture()) == {:error, :no_key}
  end

  describe "save_logo/3" do
    setup do
      team = team_fixture()
      on_exit(fn -> team.subdomain |> Team.logo_path() |> File.rm() end)
      %{team: team}
    end

    test "moves logo_at only when the bytes change", %{team: team} do
      first = ~U[2026-11-13 10:00:00.000000Z]
      later = ~U[2026-11-14 10:00:00.000000Z]

      team = RefreshD4HData.save_logo(team, {:ok, "logo one", "logo.png"}, first)
      assert team.logo_at == first
      assert team.subdomain |> Team.logo_file() |> File.read!() == "logo one"

      team = RefreshD4HData.save_logo(team, {:ok, "logo one", "logo.png"}, later)
      assert Repo.reload!(team).logo_at == first

      team = RefreshD4HData.save_logo(team, {:ok, "logo two", "logo.png"}, later)
      assert Repo.reload!(team).logo_at == later
    end

    test "gives a logo saved before logo_at its first one", %{team: team} do
      team_logo_fixture(team, "old logo")
      now = ~U[2026-11-13 10:00:00.000000Z]

      assert RefreshD4HData.save_logo(team, {:ok, "old logo", "logo.png"}, now).logo_at == now
    end

    test "a logo removed in D4H removes the file and clears logo_at", %{team: team} do
      team = RefreshD4HData.save_logo(team, {:ok, "logo", "logo.png"}, DateTime.utc_now())

      team = RefreshD4HData.save_logo(team, :none, DateTime.utc_now())

      assert Repo.reload!(team).logo_at == nil
      assert Team.logo_file(team.subdomain) == nil
    end
  end

  # Nothing else copies them, so a team that moves or changes its time zone in D4H or
  # Records sees it the next morning (#1076). The names stay the team's own (#738).
  test "a full refresh copies the team's place and time zone, not its names" do
    team = team_fixture(%{d4h_access_key: "key", d4h_team_id: 77})
    on_exit(fn -> team.subdomain |> Team.logo_path() |> File.rm() end)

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
      on_exit(fn -> team.subdomain |> Team.logo_path() |> File.rm() end)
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

  test "a key D4H rejects comes back as an error for a person to fix" do
    team = team_fixture(%{d4h_access_key: "expired-key"})
    Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 401, ""))

    assert RefreshD4HData.call(team) == {:error, {:key_rejected, 401}}

    assert RefreshD4HData.error_message(team, {:key_rejected, 401}) ==
             "D4H refused your access key (401). Save a new one in team settings."
  end
end
