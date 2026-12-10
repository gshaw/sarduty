defmodule App.Adapter.CleanUp do
  @moduledoc """
  Clean up (#1031, #1181): removes a photo's background, levels the eyes, evens the light,
  and finds the face. `config :sarduty, App.Adapter.CleanUp, mode:` picks one of three
  modes:

  - `:off`, the default. Clean up is not available, and no page mentions it.
  - `:cloudflare`, the real one (docs/photos.md#clean-up). SAR Duty finds the faces
    (Service.FaceDetector) and turns the photo to level the eyes, a Cloudflare Worker
    cuts the person out with Cloudflare Images, and SAR Duty puts them on grey
    (Service.CleanUp). It needs `url:` and `key:`, the Worker's, which
    config/runtime.exs reads from `CLEAN_UP_URL` and `CLEAN_UP_KEY`.
  - `:stand_in`, for dev and tests, with no Worker: it cuts the photo to a centred
    square and reports 1 face, where the oval is. A dev turns it on with
    `CLEAN_UP=stand-in` (config/runtime.exs).

  The person is waiting, so the call is made inline (docs/jobs.md) and gives up after 30
  seconds. A test gives the stand-in its own answer with `answer:`, a function of the
  photo and its kind, and a shorter wait with `timeout:`.
  """

  # cspell:ignore srgb (Image's name for sRGB)
  alias Service.FaceDetector

  # What the photo is: a member's, for their ID card. An activity's comes with #1035.
  @kinds [:member]
  @timeout 30_000

  @doc "Whether Clean up runs at all."
  def available?, do: mode() != :off

  @doc """
  Cleans up `jpeg`, a photo of `kind`. `{:ok, %{bytes:, faces:, face:}}`: the cleaned-up
  photo as a JPEG, how many faces it found, and where the face is in the cleaned-up
  photo, or nil with none: `x` and `y`, its centre, and `width` and `height`, as shares
  of the photo's width and height. `{:error, :off}` when Clean up is not available,
  `{:error, :timeout}` after 30 seconds, or `{:error, reason}`.
  """
  def call(jpeg, kind) when is_binary(jpeg) and kind in @kinds do
    case mode() do
      :off -> {:error, :off}
      mode -> within(config()[:timeout] || @timeout, fn -> answer(mode, jpeg, kind) end)
    end
  end

  defp answer(:cloudflare, jpeg, :member) do
    with {:ok, image} <- read(jpeg),
         taken = FaceDetector.faces(image),
         {image, faces} = level(image, taken),
         {:ok, mask} <- cut_out(image),
         {:ok, bytes} <- Service.CleanUp.finish(image, mask) do
      {:ok, %{bytes: bytes, faces: length(taken), face: face(faces, mask)}}
    end
  end

  defp answer(:stand_in, jpeg, kind), do: (config()[:answer] || (&stand_in/2)).(jpeg, kind)

  defp read(jpeg) do
    with {:ok, taken} <- Image.from_binary(jpeg),
         {:ok, image} <- Image.to_colorspace(taken, :srgb) do
      Image.flatten(image)
    end
  end

  # Turned to level the largest face's eyes, the faces are found again in the turned photo
  # to place it. The count stays the photo's as taken: the crop can cut a second face off.
  defp level(image, [main | _rest] = faces) do
    with {_degrees, _centre} = turn <- Service.CleanUp.level(main),
         {:ok, kept} <- Service.CleanUp.straighten(image, turn) do
      {kept, FaceDetector.faces(kept)}
    else
      _level_enough -> {image, faces}
    end
  end

  defp level(image, []), do: {image, []}

  defp face([main | _rest], mask),
    do: Service.CleanUp.face_box(main, Service.CleanUp.cover(mask, main), size(mask))

  defp face([], _mask), do: nil

  defp size(image), do: {Image.width(image), Image.height(image)}

  # The Worker answers the photo with a PNG of the same size, the background transparent.
  # It keeps nothing.
  defp cut_out(image) do
    with {:ok, jpeg} <- Image.write(image, :memory, suffix: ".jpg", quality: 90),
         {:ok, png} <- post(jpeg) do
      Service.CleanUp.mask(png, size(image))
    end
  end

  defp post(jpeg) do
    request =
      Req.new(
        url: config()[:url],
        body: jpeg,
        auth: {:bearer, config()[:key]},
        headers: [content_type: "image/jpeg"],
        decode_body: false,
        retry: false,
        receive_timeout: @timeout
      )

    case request |> Req.merge(Keyword.take(config(), [:plug])) |> Req.post() do
      {:ok, %Req.Response{status: 200, body: png}} -> {:ok, png}
      {:ok, %Req.Response{status: status}} -> {:error, {:cut_out, status}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp stand_in(jpeg, :member) do
    with {:ok, image} <- Image.from_binary(jpeg),
         {width, height} = {Image.width(image), Image.height(image)},
         side = min(width, height),
         {:ok, square} <-
           Image.crop(image, div(width - side, 2), div(height - side, 2), side, side),
         {:ok, bytes} <-
           Image.write(square, :memory, suffix: ".jpg", quality: 85, strip_metadata: true) do
      # The face is where Add a photo's oval is, so the square starts whole.
      {:ok, %{bytes: bytes, faces: 1, face: Service.MemberPhoto.oval()}}
    end
  end

  # Runs `fun` for up to `timeout` ms. One that crashes is an error, not this caller's
  # crash.
  defp within(timeout, fun) do
    task =
      Task.async(fn ->
        try do
          fun.()
        rescue
          exception -> {:error, exception}
        end
      end)

    case Task.yield(task, timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, answer} -> answer
      _gave_up -> {:error, :timeout}
    end
  end

  defp mode, do: config()[:mode] || :off

  defp config, do: Application.get_env(:sarduty, __MODULE__, [])
end
