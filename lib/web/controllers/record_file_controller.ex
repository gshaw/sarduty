defmodule Web.RecordFileController do
  use Web, :controller

  alias App.Adapter.FileStore
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
  alias App.Model.RecordFile

  # A file on an activity, an equipment item, or a model (#1184): one URL for everyone on
  # the team who sees it (RecordFile.find_visible!/4, find_visible_on_item!/4,
  # find_visible_on_model!/3), checked on every request, so a browser never shows a file
  # from its own copy alone. `?size=` picks the variant: `tile`, `show`, or
  # `original`, the default. `?download=1` sends the original under its name, to save,
  # as every file that is neither a photo nor a PDF always is. A file still being checked
  # for viruses is not found for everyone (RecordFile.visible/2).
  #
  # A file every member sees goes out `private, no-cache` with an ETag, so a browser
  # asks again each time and gets 304 with nothing read from the store; a grid doesn't
  # download every tile on each visit. The ETag has the file's name in it, since a 304
  # would save a renamed file under its old one. A Team admins only file is never kept
  # (`private, no-store`), as a safety report's files aren't, so a shared computer holds
  # no copy of it.
  @sizes %{"tile" => :tile, "show" => :show, "original" => :original}

  def file(conn, %{"id" => activity_id, "file_id" => id} = params) do
    send_record_file(conn, find!(conn.assigns, activity_id, id), params)
  end

  @doc "A file on an equipment item, its own or its model's (#1184 Part 3)."
  def item_file(conn, %{"id" => item_id, "file_id" => id} = params) do
    send_record_file(conn, find_on_item!(conn.assigns, item_id, id), params)
  end

  @doc "A file on an equipment model, from its own page."
  def model_file(conn, %{"id" => model_id, "file_id" => id} = params) do
    send_record_file(conn, find_on_model!(conn.assigns, model_id, id), params)
  end

  defp send_record_file(conn, file, params) do
    variant = variant(file, Map.get(@sizes, params["size"] || "original"))
    download? = params["download"] == "1"
    name = :erlang.phash2(file.name)
    etag = ~s("#{file.file_token}-#{variant}-#{name}#{if download?, do: "-d"}")

    cond do
      variant == nil ->
        send_resp(conn, :not_found, "")

      not file.admins_only and etag in get_req_header(conn, "if-none-match") ->
        conn |> put_resp_header("etag", etag) |> cache(file) |> send_resp(:not_modified, "")

      true ->
        send_variant(conn, file, variant, download?, etag)
    end
  end

  defp send_variant(conn, file, variant, download?, etag) do
    case file |> RecordFile.key(variant) |> FileStore.get() do
      {:ok, bytes} ->
        conn = if file.admins_only, do: conn, else: put_resp_header(conn, "etag", etag)

        Web.FileResponse.send(
          conn,
          %{
            body: bytes,
            content_type: RecordFile.content_type(file, variant),
            filename: file.name,
            inline?: not download? and shows?(file)
          },
          cache_control(file)
        )

      {:error, _reason} ->
        send_resp(conn, :not_found, "")
    end
  end

  # A photo or a PDF shows in the page. Any other type only downloads, so a file someone
  # added never runs as a page (#1184 AS19).
  defp shows?(%RecordFile{kind: :photo}), do: true
  defp shows?(%RecordFile{} = file), do: RecordFile.pdf?(file)

  # A variant the file doesn't keep, such as a PDF's `show`, is its original; a PDF
  # SAR Duty couldn't draw has no tile.
  defp variant(_file, nil), do: nil

  defp variant(file, variant) do
    variants = RecordFile.variants(file)

    cond do
      variant in variants -> variant
      variant == :show -> :original
      true -> nil
    end
  end

  defp cache(conn, file), do: put_resp_header(conn, "cache-control", cache_control(file))

  defp cache_control(%RecordFile{admins_only: true}), do: "private, no-store"
  defp cache_control(%RecordFile{}), do: "private, no-cache"

  # Not found for a team with Files off, an id that isn't a number, and a file the
  # person doesn't see. A team admin viewing as a member gets what the member gets.
  defp find!(%{current_team: team} = assigns, activity_id, id) do
    if !(RecordFile.on?(team) and integer?(activity_id) and integer?(id)),
      do: raise(Web.Status.NotFound)

    RecordFile.find_visible!(team, activity_id, id, %{team_admin?: assigns.team_admin?})
  end

  defp find_on_item!(%{current_team: team} = assigns, item_id, id) do
    if !(RecordFile.on?(team) and integer?(item_id) and integer?(id)),
      do: raise(Web.Status.NotFound)

    item = EquipmentItem.find!(team, item_id)
    model = EquipmentModel.for_item(item)
    RecordFile.find_visible_on_item!(item, model, id, %{team_admin?: assigns.team_admin?})
  end

  defp find_on_model!(%{current_team: team} = assigns, model_id, id) do
    if !(RecordFile.on?(team) and integer?(model_id) and integer?(id)),
      do: raise(Web.Status.NotFound)

    team
    |> EquipmentModel.find!(model_id)
    |> RecordFile.find_visible_on_model!(id, %{team_admin?: assigns.team_admin?})
  end

  defp integer?(id), do: is_binary(id) and match?({_integer, ""}, Integer.parse(id))
end
