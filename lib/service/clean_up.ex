defmodule Service.CleanUp do
  @moduledoc """
  The steps of Clean up (#1181) that SAR Duty runs itself, around Cloudflare's cut-out
  (App.Adapter.CleanUp). Before it: `level/1` and `wedge/2` turn the photo so the eyes
  are level and crop off the corners the turn leaves. After it: `finish/2` evens the
  light and colour on the person only and puts them on `#E0E0E0`, and `face_box/3`
  says where the face is, from the top of the hair to the chin.

  The numbers are the ones the tests on real photos settled (#1181): each colour moved
  at most 8%, the light stretched at most 1.2×.
  """

  # libvips' own names: an affine turn's output area and scale, its 8-bit format.
  # cspell:ignore oarea vscale UCHAR trunc
  alias Vix.Vips.Interpolate
  alias Vix.Vips.Operation

  @grey 224
  # A turn under 1° isn't worth the blur, and over 30° is more likely a wrong eye.
  @min_turn 1.0
  @max_turn 30.0
  # The person is wherever the cut-out is over this, after softening.
  @person 0.5
  @min_person 500
  @max_gain 0.08
  @max_stretch 1.2
  # The person's light runs from 3% to 97% of full, 1st to 99th percentile.
  @light_edge 0.03
  # Where the hair is: a row a third covered by the cut-out, at most a face height above
  # YuNet's box, which stops at the brow. With none, this share of a face height.
  @hair_cover 0.33
  @hair_guess 0.35
  @face_widen 1.1

  @doc "The backdrop's grey, in each of red, green, and blue."
  def grey, do: @grey

  @doc """
  Pure. How far to turn the photo, in degrees anticlockwise, to level `face`'s eyes,
  and about which point: `{degrees, {x, y}}`, or nil when the eyes are already level
  or tilted too far to trust.
  """
  def level(%{right_eye: {rx, ry}, left_eye: {lx, ly}}) do
    degrees = :math.atan2(ly - ry, lx - rx) * 180 / :math.pi()

    if abs(degrees) >= @min_turn and abs(degrees) <= @max_turn,
      do: {degrees, {(rx + lx) / 2, (ry + ly) / 2}}
  end

  @doc """
  Pure. What to keep of a `{width, height}` photo turned by `degrees`: the corners at
  the left, right, and bottom go, as `{left, top, width, height}`. Above the head they
  turn grey with the backdrop, but at the sides and bottom they would cut a grey
  triangle into the shoulders. Nil when nothing would be left.
  """
  def wedge({width, height}, degrees) do
    cut = ceil(abs(:math.sin(degrees * :math.pi() / 180)) * max(width, height))
    if width - 2 * cut > 0 and height - cut > 0, do: {cut, 0, width - 2 * cut, height - cut}
  end

  @doc """
  `image` turned by `level/1`'s `{degrees, centre}`, with `wedge/2`'s corners cropped
  off. Nil when nothing would be left.
  """
  def straighten(image, {degrees, centre}) do
    with {left, top, width, height} <- wedge({Image.width(image), Image.height(image)}, degrees),
         {:ok, turned} <- turn(image, degrees, centre) do
      Image.crop(turned, left, top, width, height)
    end
  end

  @doc "Turns `image` anticlockwise by `degrees` about `{x, y}`, keeping its size."
  def turn(image, degrees, {x, y}) do
    radians = degrees * :math.pi() / 180
    {cos, sin} = {:math.cos(radians), :math.sin(radians)}

    Operation.affine(image, [cos, sin, -sin, cos],
      idx: -x,
      idy: -y,
      odx: x,
      ody: y,
      oarea: [0, 0, Image.width(image), Image.height(image)],
      background: [@grey, @grey, @grey],
      interpolate: Interpolate.new!("bicubic")
    )
  end

  @doc """
  The cut-out's alpha, from Cloudflare's PNG, as a one-band image the size of
  `{width, height}`.
  """
  def mask(png, {width, height}) do
    with {:ok, cut} <- Image.from_binary(png),
         {:ok, alpha} <- Operation.extract_band(cut, Image.bands(cut) - 1) do
      if Image.width(alpha) == width and Image.height(alpha) == height,
        do: {:ok, alpha},
        else:
          Operation.resize(alpha, width / Image.width(alpha),
            vscale: height / Image.height(alpha)
          )
    end
  end

  @doc """
  The person, `image` where `mask` is, with their light and colour evened, on the grey
  backdrop: a JPEG.
  """
  def finish(image, mask) do
    # The cut-out's soft edge: under a quarter is background, over 90% person. A cast to
    # 8 bits clips to 0–255.
    alpha =
      mask
      |> Operation.linear!([1 / 0.65], [-0.25 * 255 / 0.65])
      |> Operation.cast!(:VIPS_FORMAT_UCHAR)
      |> Operation.linear!([1 / 255], [0.0])

    person =
      alpha
      |> Operation.relational_const!(:VIPS_OPERATION_RELATIONAL_MORE, [@person])
      |> Operation.linear!([1 / 255], [0.0])

    image
    |> even(person)
    |> Operation.cast!(:VIPS_FORMAT_UCHAR)
    |> Operation.linear!([1.0], [-@grey])
    |> Operation.multiply!(alpha)
    |> Operation.linear!([1.0], [@grey])
    |> Operation.cast!(:VIPS_FORMAT_UCHAR)
    |> Image.write(:memory, suffix: ".jpg", quality: 90, strip_metadata: true)
  end

  defp even(image, person) do
    pixels = Image.width(image) * Image.height(image)
    share = Operation.avg!(person)

    means =
      for band <- 0..2 do
        image |> Operation.extract_band!(band) |> Operation.multiply!(person) |> Operation.avg!()
      end
      |> Enum.map(&if(share > 0, do: &1 / share, else: 0.0))

    case light(means, histogram(image, person, gains(means)), share * pixels) do
      nil -> image
      %{scale: scale, offset: offset} -> Operation.linear!(image, scale, [offset])
    end
  end

  # The person's light, 0 to 255, counted over the person only.
  defp histogram(image, person, gains) do
    [red, green, blue] = gains

    light =
      image
      |> Operation.linear!([3 * 0.299 * red, 3 * 0.587 * green, 3 * 0.114 * blue], [0.0])
      |> Operation.bandmean!()
      |> Operation.linear!([1.0], [0.5])
      |> Operation.cast!(:VIPS_FORMAT_UCHAR)

    person
    |> Operation.hist_find_indexed!(light)
    |> Image.to_nx!()
    |> Nx.to_flat_list()
  end

  @doc """
  Pure. The person's light and colour fix, from their mean red, green, and blue, the
  histogram of their light after `gains/1` (256 counts), and how many pixels they
  cover: `%{scale: [red, green, blue], offset:}`, each band as `band × scale + offset`.
  Nil with too little person to measure.
  """
  def light(means, histogram, count) do
    if count >= @min_person do
      low = percentile(histogram, 1)
      high = percentile(histogram, 99)
      range = max(high - low, 1)
      stretch = ((1 - 2 * @light_edge) * 255 / range) |> min(@max_stretch)

      %{
        scale: means |> gains() |> Enum.map(&(&1 * stretch)),
        offset: @light_edge * 255 - low * stretch
      }
    end
  end

  @doc """
  Pure. How much to move each of red, green, and blue toward the person's mean grey,
  at most 8% either way, so a red jacket stays red.
  """
  def gains(means) do
    grey = Enum.sum(means) / length(means)
    Enum.map(means, &((grey / max(&1, 1)) |> max(1 - @max_gain) |> min(1 + @max_gain)))
  end

  @doc "Pure. The value `p` percent of the way through a histogram's counts, interpolated."
  def percentile(histogram, p) do
    total = Enum.sum(histogram)
    rank = p / 100 * (total - 1)
    below = value_at(histogram, floor(rank))
    above = value_at(histogram, ceil(rank))
    below + (above - below) * (rank - floor(rank))
  end

  # The value at `rank`, counting from 0 through the histogram's counts in order.
  defp value_at(histogram, rank) do
    found =
      histogram
      |> Enum.with_index()
      |> Enum.reduce_while(0, fn {count, value}, seen ->
        if seen + count > rank, do: {:halt, {:value, value}}, else: {:cont, seen + count}
      end)

    case found do
      {:value, value} -> value
      _past_the_end -> length(histogram) - 1
    end
  end

  @doc """
  The share of `face`'s columns the cut-out covers, in each row from the top of the
  photo down to the top of the face's box, for `face_box/3`.
  """
  def cover(mask, %{x: x, y: y, width: width}) do
    left = max(trunc(x), 0)
    right = min(trunc(x + width), Image.width(mask))
    rows = min(max(trunc(y), 1), Image.height(mask))

    if right > left do
      {:ok, {_columns, sums}} =
        mask
        |> Operation.extract_area!(left, 0, right - left, rows)
        |> Operation.relational_const!(:VIPS_OPERATION_RELATIONAL_MORE, [127.5])
        |> Operation.project()

      sums |> Image.to_nx!() |> Nx.to_flat_list() |> Enum.map(&(&1 / 255 / (right - left)))
    else
      List.duplicate(0.0, rows)
    end
  end

  @doc """
  Pure. Where the face is, for Service.MemberPhoto.face_placement/2: `x` and `y`, its
  centre, and `width` and `height`, as shares of the photo's `{width, height}`. YuNet's
  `face` gives the sides and the chin; `cover`, from `cover/2`, the top of the hair.
  """
  def face_box(
        %{x: x, y: y, width: width, height: height} = face,
        cover,
        {photo_width, photo_height}
      ) do
    top = hair(face, cover)
    bottom = y + height

    %{
      x: (x + width / 2) / photo_width,
      y: (top + bottom) / 2 / photo_height,
      width: @face_widen * width / photo_width,
      height: (bottom - top) / photo_height
    }
  end

  defp hair(%{y: y, height: height}, cover) do
    top =
      case Enum.find_index(cover, &(&1 > @hair_cover)) do
        nil -> y - @hair_guess * height
        row -> row
      end

    top |> max(y - height) |> min(y)
  end
end
