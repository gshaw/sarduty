defmodule App.DutyStub do
  @moduledoc """
  D4H's off call times (#1267) for a Req.Test stub: the JSON of a time as D4H sends it, its
  answers for a team with on call off, and `start/1`, which behaves as D4H did when its
  writes were tried on 2026-12-22
  (https://github.com/gshaw/sarduty/issues/1267#issuecomment-7966858311).
  """
  use Agent

  alias Service.Spans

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

  @doc "`rows` as D4H lists them: the newest alone for the list's head, or every one asked for."
  def answer(conn, rows) do
    rows = asked_for(rows, conn.query_params)

    shown =
      if conn.query_params["size"] == "1",
        do: rows |> Enum.sort_by(& &1["updatedAt"], :desc) |> Enum.take(1),
        else: rows

    Req.Test.json(conn, %{"results" => shown, "totalSize" => length(rows), "page" => 0})
  end

  defp asked_for(rows, params) do
    Enum.filter(rows, fn row ->
      (params["member_id"] == nil or to_string(row["member"]["id"]) == params["member_id"]) and
        (params["after"] == nil or DateTime.after?(time(row["endsAt"]), time(params["after"])))
    end)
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

  ## D4H, with a list that changes as it is written to

  @doc "A D4H with `rows`, from `duty/5`. `serve/2` answers its requests."
  def start(rows \\ []) do
    state = %{rows: rows, next_id: 9_000, requests: [], fails: :none, clock: nil}
    {:ok, d4h} = Agent.start_link(fn -> state end)
    d4h
  end

  @doc """
  What goes wrong from now on: `:none`; `:down`, nothing answers; `:module_off`;
  `:no_right`; `{:writes, n}`, which takes `n` more writes, then goes down for everything;
  `{:no_answer, n}`, the same, but it makes the next write before it goes; or
  `:refuses_writes`.
  """
  def fail(d4h, fails), do: Agent.update(d4h, &%{&1 | fails: fails})

  @doc "The time D4H puts in `updatedAt`, whole seconds, or nil for the real one."
  def clock(d4h, at), do: Agent.update(d4h, &%{&1 | clock: at})

  def rows(d4h), do: Agent.get(d4h, & &1.rows)

  @doc "Someone changes the list in D4H's own app."
  def change(d4h, fun), do: Agent.update(d4h, &%{&1 | rows: name_parents(fun.(&1.rows))})

  @doc "The off call hours D4H has for the member, as `{starts_at, ends_at}`, in order."
  def hours(d4h, member) do
    for row <- d4h |> rows() |> Enum.sort_by(& &1["startsAt"]),
        row["type"] == "OFF" and row["member"]["id"] == member.d4h_member_id,
        row["startsAt"] != row["endsAt"],
        do: {time(row["startsAt"]), time(row["endsAt"])}
  end

  @doc "The requests since the last look, oldest first: `{:read, params}` or `{:write, json}`."
  def requests(d4h) do
    Agent.get_and_update(d4h, &{Enum.reverse(&1.requests), %{&1 | requests: []}})
  end

  def writes(d4h), do: for({:write, json} <- requests(d4h), do: json)

  @doc "Answers a request to `/duties`, as `Req.Test.stub` gives it."
  def serve(d4h, %Plug.Conn{method: "GET"} = conn) do
    conn = Plug.Conn.fetch_query_params(conn)

    Agent.update(d4h, &%{&1 | requests: [{:read, conn.query_params} | &1.requests]})

    case Agent.get(d4h, & &1.fails) do
      :down -> Req.Test.transport_error(conn, :timeout)
      :module_off -> module_off(conn)
      :no_right -> no_right(conn)
      _up -> answer(conn, rows(d4h))
    end
  end

  def serve(d4h, %Plug.Conn{method: "POST"} = conn) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    json = Jason.decode!(body)

    case Agent.get_and_update(d4h, &take_write(&1, json)) do
      :down -> Req.Test.transport_error(conn, :timeout)
      :refused -> refuse(conn, "You do not have permission to perform this action")
      nil -> Plug.Conn.send_resp(conn, 204, "")
      row -> Req.Test.json(conn, row)
    end
  end

  defp take_write(state, json) do
    state = %{state | requests: [{:write, json} | state.requests]}

    case state.fails do
      :down -> {:down, state}
      {:writes, 0} -> {:down, %{state | fails: :down}}
      {:writes, n} -> make(%{state | fails: {:writes, n - 1}}, json)
      {:no_answer, 0} -> {:down, %{elem(make(state, json), 1) | fails: :down}}
      {:no_answer, n} -> make(%{state | fails: {:no_answer, n - 1}}, json)
      :refuses_writes -> {:refused, state}
      _none -> make(state, json)
    end
  end

  # Off call time joins what it touches with the same note, and cuts what has another. On
  # call time cuts what is under it, and leaves one with no length where it starts one.
  defp make(state, json) do
    {theirs, others} = Enum.split_with(state.rows, &(&1["member"]["id"] == json["memberId"]))
    now = state.clock || DateTime.utc_now(:second)
    {new, rows} = write(theirs, json, now)
    {rows, next_id} = give_ids(rows, state.next_id)
    {new && hd(rows), %{state | rows: name_parents(others ++ rows), next_id: next_id}}
  end

  defp write(theirs, %{"type" => "ON"} = json, now),
    do: {nil, Enum.flat_map(theirs, &cut(&1, span(json), now, true))}

  defp write(theirs, %{"type" => "OFF"} = json, now) do
    span = span(json)

    {joined, rest} = Enum.split_with(theirs, &joins?(&1, span))
    [whole] = Spans.union([span | Enum.map(joined, &span/1)])
    {starts_at, ends_at} = Spans.times(whole)
    member = %App.Model.Member{d4h_member_id: json["memberId"]}
    new = duty(nil, member, starts_at, ends_at, %{"updatedAt" => iso(now)})
    {new, [new | Enum.flat_map(rest, &cut(&1, whole, now, false))]}
  end

  defp joins?(row, span),
    do: row["type"] == "OFF" and row["notes"] == nil and Spans.touch?([span(row)], [span])

  defp cut(row, span, now, leaves_empty?) do
    if row["type"] == "OFF" and Spans.overlap?([span(row)], [span]),
      do: row |> parts(span, now) |> Enum.concat(empty(row, span, leaves_empty?)),
      else: [row]
  end

  # The first part keeps the id.
  defp parts(row, span, now) do
    for {part, index} <- [span(row)] |> Spans.subtract([span]) |> Enum.with_index() do
      {starts_at, ends_at} = Spans.times(part)
      id = if index == 0, do: row["id"]
      hours = %{"id" => id, "startsAt" => iso(starts_at), "endsAt" => iso(ends_at)}
      row |> Map.merge(hours) |> Map.put("updatedAt", iso(now))
    end
  end

  defp empty(row, {from, to}, true) do
    {starts, ends} = span(row)

    if from <= starts and to < ends,
      do: [%{row | "id" => nil, "endsAt" => row["startsAt"]}],
      else: []
  end

  defp empty(_row, _span, false), do: []

  defp span(json),
    do: Spans.span(%{starts_at: time(json["startsAt"]), ends_at: time(json["endsAt"])})

  defp give_ids(rows, next_id) do
    Enum.map_reduce(rows, next_id, fn
      %{"id" => nil} = row, id -> {%{row | "id" => id}, id + 1}
      row, id -> {row, id}
    end)
  end

  # With a repeat's first day gone, the next one is every other day's parent.
  defp name_parents(rows) do
    first = first_days(rows)

    Enum.map(rows, fn row ->
      if row["parent"], do: put_in(row, ["parent", "id"], first[row["parent"]["id"]]), else: row
    end)
  end

  defp first_days(rows) do
    ids = MapSet.new(rows, & &1["id"])
    days = Enum.group_by(rows, & &1["parent"]["id"], & &1["id"])
    Map.new(days, fn {id, days} -> {id, if(id in ids, do: id, else: Enum.min(days))} end)
  end

  @doc "A stub for a team's D4H: `/duties` is `d4h`, and every other list is empty."
  def stub(d4h) do
    Req.Test.stub(App.Adapter.D4H, fn conn ->
      if "duties" in conn.path_info,
        do: serve(d4h, conn),
        else: Req.Test.json(conn, %{"results" => [], "totalSize" => 0, "page" => 0})
    end)
  end

  defp time(iso) do
    {:ok, at, 0} = DateTime.from_iso8601(iso)
    at
  end

  defp iso(%DateTime{} = at), do: DateTime.to_iso8601(at)
end
