defmodule App.DutyStub do
  @moduledoc """
  D4H's `/duties` list (#1267) for a Req.Test stub: the JSON of an off call time as D4H
  sends it, and D4H's answer for a team with on call off.
  """

  @doc "An off call time as D4H lists it. `attrs` has D4H's string keys."
  def duty(id, %App.Model.Member{} = member, starts_at, ends_at, attrs \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "type" => "OFF",
        "notes" => nil,
        "startsAt" => iso(starts_at),
        "endsAt" => iso(ends_at),
        "parent" => nil,
        "repeat" => nil,
        "member" => %{"id" => member.d4h_member_id, "resourceType" => "Member"},
        "updatedAt" => "2026-12-20T09:00:00.000Z"
      },
      attrs
    )
  end

  @doc "`rows` as D4H lists them: the newest alone for the list's head, or every one."
  def answer(conn, rows) do
    shown = if conn.query_params["size"] == "1", do: Enum.take(rows, 1), else: rows
    Req.Test.json(conn, %{"results" => shown, "totalSize" => length(rows), "page" => 0})
  end

  @doc "D4H's 403 for a team with on call off."
  def module_off(conn),
    do: refuse(conn, "The required modules are not enabled for this context")

  @doc "D4H's 403 for a key without the right."
  def no_right(conn), do: refuse(conn, "You do not have permission to perform this action")

  defp refuse(conn, detail) do
    conn
    |> Plug.Conn.put_status(403)
    |> Req.Test.json(%{"title" => "Forbidden", "detail" => detail})
  end

  defp iso(%DateTime{} = at), do: DateTime.to_iso8601(at)
end
