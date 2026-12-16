defmodule App.EquipmentStub do
  @moduledoc """
  Stands in for a D4H team's equipment in tests of a batch (#1224), through the adapter's
  `Req.Test` stub. It starts with the team's copy, keeps what's added, and answers the
  next read with it. `answer/2` sets what a request gets instead: a status to refuse with,
  `:lost` to do it and drop the connection, or `:dropped` to drop it and do nothing.
  `writes/1` are the writes it was asked for, oldest first.
  """

  import ExUnit.Callbacks, only: [start_supervised!: 1]

  alias App.Model.EquipmentItem
  alias App.Model.EquipmentKind
  alias App.Model.EquipmentPlace
  alias App.Repo
  alias Plug.Conn

  @lists ~w(/equipment /equipment-kinds /equipment-categories /equipment-locations
            /equipment-brands /equipment-models /equipment-retired-reasons /documents)

  def start(team, seed \\ %{}) do
    lists = @lists |> Map.new(&{&1, []}) |> Map.merge(copy(team)) |> Map.merge(seed)
    state = %{lists: lists, next: 5001, writes: [], answer: fn _method, _path, _body -> nil end}
    stub = start_supervised!({Agent, fn -> state end})
    Req.Test.stub(App.Adapter.D4H, &request(&1, stub))
    stub
  end

  def answer(stub, fun), do: Agent.update(stub, &%{&1 | answer: fun})
  def writes(stub), do: stub |> Agent.get(& &1.writes) |> Enum.reverse()
  def forget(stub), do: Agent.update(stub, &%{&1 | writes: []})
  def list(stub, path), do: Agent.get(stub, & &1.lists[path])

  @doc "Adds a record to D4H as someone else would, and returns its id."
  def add(stub, path, record), do: Agent.get_and_update(stub, &keep(&1, path, record))

  def delete(stub, path, id) do
    Agent.update(stub, fn state ->
      update_in(state.lists[path], fn records -> Enum.reject(records, &(&1["id"] == id)) end)
    end)
  end

  defp copy(team) do
    %{
      "/equipment" => for(i <- EquipmentItem.get_all(team.id), do: item(i)),
      "/equipment-kinds" => for(k <- Repo.all(EquipmentKind), k.team_id == team.id, do: kind(k)),
      "/equipment-locations" =>
        for(
          p <- EquipmentPlace.get_all(team),
          do: %{"id" => p.d4h_location_id, "title" => p.title}
        )
    }
  end

  defp item(item) do
    %{
      "id" => item.d4h_equipment_id,
      "ref" => item.title,
      "type" => "EQUIPMENT",
      "status" => String.upcase(item.status),
      "barcode" => item.barcode,
      "serial" => item.serial,
      "location" => location(item),
      "kind" => %{"id" => item.d4h_kind_id}
    }
  end

  defp location(%{d4h_container_id: id}) when is_integer(id),
    do: %{"resourceType" => "Equipment", "id" => id}

  defp location(%{d4h_location_id: id}) when is_integer(id),
    do: %{"resourceType" => "EquipmentLocation", "id" => id}

  defp location(_item), do: nil

  defp kind(kind) do
    %{
      "id" => kind.d4h_kind_id,
      "title" => kind.title,
      "type" => String.upcase(kind.item_type),
      "category" => %{"id" => kind.d4h_category_id}
    }
  end

  defp request(conn, stub) do
    path = String.replace(conn.request_path, ~r{^/v3/team/\d+}, "")
    {body, conn} = body(conn)
    answer = Agent.get(stub, & &1.answer).(conn.method, path, body)
    reply(conn, stub, path, body, answer)
  end

  defp body(%{method: "GET"} = conn), do: {nil, Conn.fetch_query_params(conn)}

  defp body(conn) do
    if conn |> Conn.get_req_header("content-type") |> to_string() =~ "multipart" do
      parsed = Plug.Parsers.call(conn, Plug.Parsers.init(parsers: [:multipart]))
      {parsed.body_params, parsed}
    else
      {:ok, body, conn} = Conn.read_body(conn)
      {Jason.decode!(body), conn}
    end
  end

  defp reply(conn, _stub, _path, _body, :dropped), do: Req.Test.transport_error(conn, :timeout)

  defp reply(%{method: "GET"} = conn, _stub, _path, _body, status) when is_integer(status),
    do: refuse(conn, status)

  defp reply(%{method: "GET"} = conn, stub, "/documents", _body, answer) do
    documents = stub |> list("/documents") |> Enum.filter(&listed?(&1, conn.query_params))
    page(conn, documents, answer)
  end

  defp reply(%{method: "GET"} = conn, stub, "/documents/" <> path, _body, _answer) do
    [id, "download"] = String.split(path, "/")
    document = stub |> list("/documents") |> Enum.find(&("#{&1["id"]}" == id))
    conn |> Conn.put_resp_content_type("image/jpeg") |> Conn.send_resp(200, document["bytes"])
  end

  defp reply(%{method: "GET"} = conn, stub, path, _body, answer),
    do: page(conn, list(stub, path) || [], answer)

  defp reply(conn, stub, path, body, answer) do
    Agent.update(stub, &%{&1 | writes: [{conn.method, path, body} | &1.writes]})
    if is_integer(answer), do: refuse(conn, answer), else: added(conn, stub, path, body, answer)
  end

  defp listed?(document, query) do
    target = document["targetResource"]

    "#{document["profile"]}" == query["profile"] and
      target["resourceType"] == query["target_resource_type"] and
      query["target_resource_id"] in [nil, "#{target["id"]}"]
  end

  defp page(conn, records, answer) do
    records = Enum.map(records, &Map.delete(&1, "bytes"))
    extra = if answer == :short, do: 1, else: 0
    Req.Test.json(conn, %{"results" => records, "totalSize" => length(records) + extra})
  end

  defp added(conn, stub, path, body, answer) do
    record = record(path, body)
    id = add(stub, path, record)

    if answer == :lost,
      do: Req.Test.transport_error(conn, :closed),
      else: conn |> Conn.put_status(201) |> Req.Test.json(answered(record, id))
  end

  defp answered(record, id), do: record |> Map.delete("bytes") |> Map.put("id", id)

  defp refuse(conn, status),
    do: conn |> Conn.put_status(status) |> Req.Test.json(%{"title" => "No"})

  defp keep(state, path, record) do
    record = Map.put_new(record, "id", state.next)
    state = update_in(state.lists[path], &Enum.concat(&1, [record]))
    {record["id"], %{state | next: state.next + 1}}
  end

  defp record("/equipment", body) do
    body
    |> Map.take(~w(ref barcode serial notes dateExpires location quantity))
    |> Map.merge(%{"type" => "EQUIPMENT", "status" => "OPERATIONAL"})
    |> Map.put("kind", %{"id" => body["kindId"]})
  end

  defp record("/equipment-kinds", body) do
    body |> Map.take(~w(title type)) |> Map.put("category", %{"id" => body["categoryId"]})
  end

  defp record("/documents", body) do
    %{
      "title" => body["title"],
      "profile" => body["profile"] == "true",
      "restricted" => body["restricted"],
      "fileExt" => "jpeg",
      "fileType" => "image/jpeg",
      "fileSize" => 100,
      "bytes" => File.read!(body["file"].path),
      "createdAt" => "2026-12-15T18:00:00.000Z",
      "targetResource" => %{
        "resourceType" => body["targetResourceType"],
        "id" => String.to_integer(body["targetResourceId"])
      }
    }
  end

  defp record(_path, body), do: body
end
