defmodule App.SafetyReportStub do
  @moduledoc """
  D4H's three health and safety lists (#841) for a Req.Test stub, and the JSON of a
  report, a category, and a severity as D4H sends them.
  """

  @doc "A report as D4H lists it. `attrs` has D4H's string keys."
  def report(id, attrs \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "startsAt" => "2026-10-30T23:20:00.000Z",
        "description" => "Slipped on wet rock on the descent.",
        "cause" => nil,
        "measures" => nil,
        "address" => nil,
        "location" => nil,
        "targetResource" => nil,
        "category" => %{"id" => 1, "resourceType" => "HealthSafetyCategory"},
        "severity" => %{"id" => 2, "resourceType" => "HealthSafetySeverity"},
        "approvedAt" => "1970-01-01T00:00:00.000Z",
        "customFieldValues" => [],
        "updatedAt" => "2026-10-31T01:00:00.000Z"
      },
      attrs
    )
  end

  def category(id, title), do: %{"id" => id, "title" => title, "colour" => "#ff0000"}
  def severity(id, title), do: %{"id" => id, "title" => title, "score" => id}

  def document(id, report_id, attrs \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "title" => "slope.jpg",
        "fileExt" => "jpg",
        "fileSize" => 2048,
        "fileType" => "image/jpeg",
        "targetResource" => %{"id" => report_id, "resourceType" => "HealthSafetyReport"}
      },
      attrs
    )
  end

  @doc """
  Answers a request to one of the three lists or the reports' documents, or nil for any other path. `lists` maps
  "health-safety-reports", "-categories" and "-severities", and "documents" for the
  reports' documents, to their rows, or to a status D4H answers instead, such as 403. A
  list left out is empty.
  """
  def answer(conn, lists) do
    list = List.last(conn.path_info)

    if String.starts_with?(list, "health-safety-") or report_documents?(conn) do
      case Map.get(lists, list, []) do
        status when is_integer(status) ->
          conn
          |> Plug.Conn.put_status(status)
          |> Req.Test.json(%{
            "title" => "Forbidden",
            "detail" => "The required modules are not enabled for this context"
          })

        rows ->
          Req.Test.json(conn, %{"results" => rows, "totalSize" => length(rows), "page" => 0})
      end
    end
  end

  defp report_documents?(conn) do
    conn.path_info |> List.last() == "documents" and
      Plug.Conn.fetch_query_params(conn).query_params["target_resource_type"] ==
        "HealthSafetyReport"
  end
end
