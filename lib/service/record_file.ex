defmodule Service.RecordFile do
  @moduledoc """
  A file on its way to a record (#1184): a photo or a PDF, told apart by its contents,
  never its name. `check/2` says whether a file that just uploaded is one SAR Duty keeps.
  `prepare/2` makes what it keeps.

  A photo becomes three JPEGs with no location or camera data: the original at its full
  size, a copy up to 2048 px to show, and one up to 600 px for tiles. HEIC is read where
  the server can, and a photo that wasn't a JPEG is named `.jpeg`. A PDF is kept as it
  came, with a picture of its first page and its page count when SAR Duty can work them
  out. Nothing here keeps a file: App.Operation.AddFiles does.
  """

  alias Service.Format

  @max_bytes 25_000_000
  @max_files 20
  @show_side 2048
  @tile_side 600
  # The first page's picture shows as a tile and, on a phone, in place of the PDF.
  @page_ppi 96
  # A PDF of a few KB can claim a page of 200 inches that takes gigabytes to draw, on a
  # server with 1 GB for every team. A real page draws in well under 256 MB.
  @draw_memory_mb 512

  @doc "The largest file Add files takes."
  def max_bytes, do: @max_bytes

  @doc "The most files in one send."
  def max_files, do: @max_files

  @doc """
  Whether `bytes` is a file SAR Duty keeps, from its first bytes and, for a photo, its
  header, with nothing decoded: `:ok`, or `{:error, text}` saying what to do instead.
  """
  def check(bytes) when is_binary(bytes) do
    type = Service.MemberFile.type(bytes)

    with :ok <- check_size(bytes),
         :ok <- check_type(type),
         :ok <- check_photo(type, bytes) do
      :ok
    else
      error -> {:error, error_text(type, error)}
    end
  end

  @doc """
  What SAR Duty keeps of `bytes`, picked as `name`: `{:ok, %{kind:, name:, content_type:,
  size:, width:, height:, pages:, files:}}`, where `files` maps each variant to its bytes,
  or `{:error, text}`. `size` is the kept original's. A copy from D4H passes its own
  `max_bytes` (App.Operation.CopyD4HFiles).
  """
  def prepare(bytes, name, max_bytes \\ @max_bytes)
      when is_binary(bytes) and is_binary(name) do
    type = Service.MemberFile.type(bytes)

    with :ok <- check_size(bytes, max_bytes),
         :ok <- check_type(type),
         {:ok, prepared} <- prepare_type(type, bytes, name) do
      {:ok, prepared}
    else
      error -> {:error, error_text(type, error)}
    end
  end

  # A PDF can be made to count slowly; past this, it is added without its count.
  @count_ms 5_000

  defp count_pages(bytes) do
    task = Task.async(fn -> Service.PDFPages.count(bytes) end)

    case Task.yield(task, @count_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, pages}} -> pages
      _other -> nil
    end
  end

  defp prepare_type(:pdf, bytes, name) do
    pages = count_pages(bytes)

    files =
      case Service.PDFImages.first_page(bytes, @page_ppi, memory_mb: @draw_memory_mb) do
        {:ok, png} -> %{original: bytes, tile: png}
        {:error, _reason} -> %{original: bytes}
      end

    {width, height} = if png = files[:tile], do: png_size(png), else: {nil, nil}

    {:ok,
     %{
       kind: :document,
       name: name,
       content_type: "application/pdf",
       size: byte_size(bytes),
       pages: if(is_integer(pages), do: pages),
       width: width,
       height: height,
       files: files
     }}
  end

  defp prepare_type(_photo, bytes, name) do
    with {:ok, original} <- Service.Image.full_jpeg(bytes),
         {:ok, show} <- Service.Image.jpeg(bytes, @show_side),
         {:ok, tile} <- Service.Image.jpeg(bytes, @tile_side),
         {:ok, image} <- Image.from_binary(original) do
      {:ok,
       %{
         kind: :photo,
         name: jpeg_name(name),
         content_type: "image/jpeg",
         size: byte_size(original),
         pages: nil,
         width: Image.width(image),
         height: Image.height(image),
         files: %{original: original, show: show, tile: tile}
       }}
    end
  end

  defp png_size(<<0x89, "PNG", _::binary-size(12), width::32, height::32, _rest::binary>>),
    do: {width, height}

  defp png_size(_png), do: {nil, nil}

  @doc ~S(A photo's name once it's a JPEG: "IMG_4127.HEIC" is "IMG_4127.jpeg", and "a.jpg" stays.)
  def jpeg_name(name) do
    ext = name |> Path.extname() |> String.downcase()

    cond do
      ext in [".jpg", ".jpeg"] -> name
      Path.rootname(name) == "" -> "Photo.jpeg"
      true -> Path.rootname(name) <> ".jpeg"
    end
  end

  defp check_size(bytes, max_bytes \\ @max_bytes),
    do: if(byte_size(bytes) > max_bytes, do: {:error, :too_large}, else: :ok)

  defp check_type(:unknown), do: {:error, :type}
  defp check_type(_type), do: :ok

  defp check_photo(:pdf, _bytes), do: :ok
  defp check_photo(_photo, bytes), do: Service.Image.check(bytes)

  # What to do instead. The image library's own words never reach the page.
  defp error_text(_type, {:error, :too_large}),
    do: "Select files under #{Format.file_size(@max_bytes)} each."

  defp error_text(_type, {:error, :type}),
    do: "Select photos or PDFs. SAR Duty cannot read this file."

  defp error_text(_type, {:error, :too_many_pixels}),
    do: "SAR Duty cannot read a photo this large. Select a smaller photo."

  defp error_text(:heic, _error), do: "SAR Duty cannot read this photo. Select a JPEG."
  defp error_text(_type, _error), do: "SAR Duty cannot read this photo. Select another."
end
