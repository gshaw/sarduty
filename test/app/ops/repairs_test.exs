defmodule App.Ops.RepairsTest do
  use App.DataCase

  import App.DataFixtures

  alias App.Adapter.D4H
  alias App.Ops.Repairs

  @now ~U[2026-12-21 20:00:00Z]

  defp repair(attrs \\ %{}) do
    %{
      "id" => 1,
      "status" => "NOT_STARTED",
      "cause" => "UNKNOWN",
      "createdAt" => "2026-12-01T10:00:00.000Z",
      "completedAt" => nil,
      "dueAt" => nil,
      "cost" => 0,
      "description" => nil,
      "assigned" => %{"resourceType" => "Member", "id" => nil},
      "originator" => nil
    }
    |> Map.merge(attrs)
    |> D4H.Repair.build()
  end

  defp completed(created_at, completed_at),
    do:
      repair(%{
        "status" => "COMPLETED",
        "createdAt" => created_at,
        "completedAt" => completed_at
      })

  test "a repair with nothing filled in counts as open and new, and nothing else" do
    assert Repairs.row({:ok, [repair()], 0}, @now) == ["ok", 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0]
  end

  test "counts each part that's filled in" do
    full =
      repair(%{
        "status" => "IN_PROGRESS",
        "cause" => "PLANNED_MAINTENANCE",
        "assigned" => %{"resourceType" => "Member", "id" => 5},
        "dueAt" => "2026-12-30T10:00:00.000Z",
        "cost" => 12.5,
        "description" => "Oil change",
        "originator" => %{"resourceType" => "EquipmentInspectionResult", "id" => 9}
      })

    assert Repairs.row({:ok, [full], 3}, @now) == ["ok", 1, 1, 1, 0, 1, 1, 1, 1, 1, 1, 1, 3]
  end

  test "within a day is completed less than 24 hours after it was added" do
    repairs = [
      completed("2026-12-01T10:00:00.000Z", "2026-12-02T09:59:59.000Z"),
      completed("2026-12-01T10:00:00.000Z", "2026-12-02T10:00:00.000Z"),
      # Added after the work, with the day it was done.
      completed("2025-06-01T10:00:00.000Z", "2025-05-20T10:00:00.000Z")
    ]

    row = Repairs.row({:ok, repairs, nil}, @now)
    assert ["ok", 3, 0, 2, 2 | _rest] = row
    assert List.last(row) == "-"
  end

  test "one row a D4H team, whatever its answer, and Records teams left out" do
    for {name, key} <- [ok: "ok", off: "off", bad: "bad", nokey: nil],
        do: team_fixture(%{subdomain: "t-#{name}", d4h_access_key: key})

    team_fixture(%{subdomain: "t-records", d4h_api_host: D4H.records_host()})

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      case {Plug.Conn.get_req_header(conn, "authorization"), List.last(conn.path_info)} do
        {["Bearer ok"], "repairs"} ->
          page(conn, [
            %{"id" => 1, "status" => "NOT_STARTED", "createdAt" => "2020-01-01T00:00:00.000Z"}
          ])

        {["Bearer ok"], "documents"} ->
          conn = Plug.Conn.fetch_query_params(conn)
          assert conn.query_params["target_resource_type"] == "Repair"
          page(conn, [%{"id" => 1}, %{"id" => 2}])

        {["Bearer off"], "repairs"} ->
          conn |> Plug.Conn.put_status(403) |> Req.Test.json(%{"title" => "Forbidden"})

        {["Bearer bad"], "repairs"} ->
          conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{"title" => "Unauthorized"})
      end
    end)

    assert {:ok, %{columns: columns, rows: rows}} = Repairs.run([])
    assert Enum.all?(rows, &(length(&1) == length(columns)))

    assert Enum.map(rows, &Enum.take(&1, 4)) == [
             ["t-bad", "failed (401)", "-", "-"],
             ["t-nokey", "no key", "-", "-"],
             ["t-off", "off", "-", "-"],
             ["t-ok", "ok", 1, 1]
           ]

    assert rows |> List.last() |> List.last() == 2
  end

  test "refuses arguments" do
    assert Repairs.run(["southfraser"]) == {:error, "Usage: repairs"}
  end

  defp page(conn, results),
    do: Req.Test.json(conn, %{"results" => results, "totalSize" => length(results)})
end
