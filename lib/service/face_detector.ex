defmodule Service.FaceDetector do
  @moduledoc """
  Finds the faces in a photo for Clean up (#1181), with YuNet: OpenCV's face detector,
  `face_detection_yunet_2023mar.onnx` from opencv_zoo, in `priv/models/` beside its MIT
  license, run by Ortex. It reads a copy shrunk to 640 px on its longer side, keeps
  faces scored 0.8 or more, and drops any under 35% of the largest one's width: a
  poster, or someone far behind.

  `faces/1` gives each face in the photo's own pixels, largest first: `x` and `y`, its
  box's top left, `width` and `height`, and `right_eye` and `left_eye`, the person's own,
  as `{x, y}`. `decode/2` and `keep/1` are the pure part, after OpenCV's
  `FaceDetectorYN`.
  """

  alias Vix.Vips.Image
  alias Vix.Vips.Operation

  @model "models/face_detection_yunet_2023mar.onnx"
  # The model takes one 640 × 640 BGR photo, 0 to 255 in each band.
  @side 640
  @strides [8, 16, 32]
  @min_score 0.8
  # OpenCV's FaceDetectorYN default: a box overlapping a better one by more is the same face.
  @overlap 0.3
  @small_face 0.35

  @doc "The faces in `image`, a Vix image in sRGB, largest first."
  def faces(%Vix.Vips.Image{} = image) do
    width = Image.width(image)
    scale = min(@side / max(width, Image.height(image)), 1.0)
    small = if scale < 1, do: Operation.resize!(image, scale), else: image
    scale = Image.width(small) / width

    model()
    |> Ortex.run(input(small))
    |> Tuple.to_list()
    |> Enum.map(&Nx.to_binary/1)
    |> decode(@side)
    |> Enum.map(&unscale(&1, scale))
    |> keep()
  end

  # The photo as the model takes it: padded with black to 640 × 640, its bands as blue,
  # green, red planes of 32-bit floats.
  defp input(small) do
    padded = Operation.embed!(small, 0, 0, @side, @side, extend: :VIPS_EXTEND_BLACK)
    {:ok, floats} = padded |> Operation.cast!(:VIPS_FORMAT_FLOAT) |> Image.copy_memory()

    [2, 1, 0]
    |> Enum.map(fn band ->
      {:ok, plane} = floats |> Operation.extract_band!(band) |> Image.write_to_binary()
      plane
    end)
    |> IO.iodata_to_binary()
    |> Nx.from_binary(:f32)
    |> Nx.reshape({1, 3, @side, @side})
  end

  @doc """
  Pure. The faces in the model's 12 outputs, as 32-bit float binaries in its order: the
  class, object, box, and landmark scores at strides 8, 16, and 32. `side` is the
  model's input. Faces in the model's pixels, before `keep/1`.
  """
  def decode(outputs, side) when length(outputs) == 12 do
    [cls, obj, boxes, points] = Enum.chunk_every(outputs, 3)

    [@strides, cls, obj, boxes, points]
    |> Enum.zip()
    |> Enum.flat_map(&decode_stride(&1, side))
  end

  defp decode_stride({stride, cls, obj, boxes, points}, side) do
    cols = div(side, stride)

    for {score, index} <- scores(cls, obj) do
      cell = {stride, div(index, cols), rem(index, cols)}

      cell
      |> box(binary_part(boxes, index * 16, 16))
      |> Map.merge(eyes(cell, binary_part(points, index * 40, 40)))
      |> Map.put(:score, score)
    end
  end

  # Each cell scored 0.8 or more, with its index.
  defp scores(cls, obj) do
    cls
    |> floats()
    |> Enum.zip(floats(obj))
    |> Enum.with_index()
    |> Enum.map(fn {{cls, obj}, index} -> {:math.sqrt(clamp(cls) * clamp(obj)), index} end)
    |> Enum.filter(fn {score, _index} -> score >= @min_score end)
  end

  defp box({stride, _row, _col} = cell, bytes) do
    [dx, dy, dw, dh] = floats(bytes)
    {x, y} = at(cell, dx, dy)
    {width, height} = {:math.exp(dw) * stride, :math.exp(dh) * stride}
    %{x: x - width / 2, y: y - height / 2, width: width, height: height}
  end

  defp eyes(cell, bytes) do
    [rx, ry, lx, ly | _rest] = floats(bytes)
    %{right_eye: at(cell, rx, ry), left_eye: at(cell, lx, ly)}
  end

  defp at({stride, row, col}, x, y), do: {(x + col) * stride, (y + row) * stride}

  @doc """
  Pure. One face per person, largest first: the best of any boxes that overlap by over
  30%, then none under 35% of the largest one's width.
  """
  def keep(faces) do
    kept =
      faces
      |> Enum.sort_by(& &1.score, :desc)
      |> Enum.reduce([], fn face, kept ->
        if Enum.any?(kept, &(overlap(&1, face) > @overlap)), do: kept, else: [face | kept]
      end)
      |> Enum.sort_by(& &1.width, :desc)

    case kept do
      [] -> []
      [largest | _rest] -> Enum.filter(kept, &(&1.width >= @small_face * largest.width))
    end
  end

  defp overlap(a, b) do
    across = min(a.x + a.width, b.x + b.width) - max(a.x, b.x)
    down = min(a.y + a.height, b.y + b.height) - max(a.y, b.y)
    shared = max(across, 0) * max(down, 0)
    shared / (a.width * a.height + b.width * b.height - shared)
  end

  defp unscale(face, scale) do
    point = fn {x, y} -> {x / scale, y / scale} end

    %{
      face
      | x: face.x / scale,
        y: face.y / scale,
        width: face.width / scale,
        height: face.height / scale,
        right_eye: point.(face.right_eye),
        left_eye: point.(face.left_eye)
    }
  end

  defp floats(binary), do: for(<<float::float-32-native <- binary>>, do: float)

  defp clamp(score), do: score |> max(0.0) |> min(1.0)

  # Loaded once and kept: about 230 KB.
  defp model do
    case :persistent_term.get(__MODULE__, nil) do
      nil ->
        model = :sarduty |> Application.app_dir(["priv", @model]) |> Ortex.load()
        :persistent_term.put(__MODULE__, model)
        model

      model ->
        model
    end
  end
end
