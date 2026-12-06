defmodule App.Operation.LoadDocument do
  @moduledoc """
  A document in D4H, fetched with the team's key each time someone opens it: nothing is
  stored here. An award's certificate (#314, App.Operation.LoadCertificate) and a safety
  report's photos and PDFs (#841) open this way.
  """

  alias App.Adapter.D4H
  alias App.Model.Team

  # cspell:ignore webp -- the WebP image type's MIME subtype
  # Opened in the browser. Anything else downloads: a file a member attached in D4H must
  # never run as a page on SAR Duty's domain, so no HTML and no SVG.
  @inline ~w(application/pdf image/png image/jpeg image/gif image/webp)

  @doc """
  `{:ok, %{body:, content_type:, filename:, inline?:}}`, named from `title`, or `:error`
  when D4H refuses. An empty title names it `fallback`.
  """
  def call(%Team{} = team, d4h_document_id, title, fallback) do
    case team |> D4H.build_context_from_team() |> D4H.fetch_document(d4h_document_id) do
      {:ok, body, content_type} ->
        type = content_type |> String.split(";") |> hd() |> String.trim() |> String.downcase()

        {:ok,
         %{
           body: body,
           content_type: type,
           filename: filename(title, type, fallback),
           inline?: type in @inline
         }}

      {:error, _response} ->
        :error
    end
  end

  @doc ~s(The file's name: "Standard First Aid.pdf", from the title and the type.)
  def filename(title, content_type, fallback) do
    name =
      title
      |> String.replace(~r/[^\w\s-]/u, "")
      |> String.replace(~r/\s+/u, " ")
      |> String.trim()

    name = if name == "", do: fallback, else: name

    case MIME.extensions(content_type) do
      [ext | _] -> "#{name}.#{ext}"
      [] -> name
    end
  end
end
