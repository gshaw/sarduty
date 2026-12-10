defmodule Service.CleanUp do
  @moduledoc """
  The steps of Clean up (#1181) that SAR Duty runs itself, around Cloudflare's cut-out
  (App.Adapter.CleanUp). Before it: `level/1` and `wedge/2` turn the photo so the eyes
  are level and crop off the bottom corners the turn leaves. After it: `finish/2` puts
  the person, as taken, on `#E0E0E0`, and `face_box/3` says where the face is, from the
  top of the hair to the chin.

  No light or colour fix: on 109 real photos (#1181) the plain cut-out looked better
  every time. A dark photo still gets its warning (Service.MemberPhoto.dark?/1).
  """

  # libvips' own names: an affine turn's output area and scale, its 8-bit format.
  # cspell:ignore oarea vscale UCHAR trunc
  alias Vix.Vips.Interpolate
  alias Vix.Vips.Operation

  @grey 224
  # A turn under 1° isn't worth the blur, and over 30° is more likely a wrong eye.
  @min_turn 1.0
  @max_turn 30.0
  # Where the hair is: a row a third covered by the cut-out, at most a face height above
  # YuNet's box, which stops at the brow. With none, this share of a face height.
  @hair_cover 0.33
  @hair_guess 0.35
  @face_widen 1.1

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
  Pure. What to keep of a `{width, height}` photo turned by `degrees`: the bottom loses
  the height of the empty corners there, `ceil(|sin a| × width)`, as `{left, top,
  width, height}`, since they would cut a grey triangle into the shoulders. The other
  corners stay: they turn grey with the backdrop. Cropping the sides too cut close
  photos into the face (#1181). Nil when nothing would be left.
  """
  def wedge({width, height}, degrees) do
    cut = ceil(abs(:math.sin(degrees * :math.pi() / 180)) * width)
    if height - cut > 0, do: {0, 0, width, height - cut}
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
  The cut-out's alpha, from Cloudflare's PNG, as a one-band image. `{:error,
  :no_cut_out}` unless the PNG has alpha and is `{width, height}`, the photo's size.
  """
  def mask(png, {width, height}) do
    with {:ok, cut} <- Image.from_binary(png),
         true <-
           Image.has_alpha?(cut) and Image.width(cut) == width and Image.height(cut) == height do
      Operation.extract_band(cut, Image.bands(cut) - 1)
    else
      _no_cut_out -> {:error, :no_cut_out}
    end
  end

  @doc "The person, `image` where `mask` is, as taken, on the grey backdrop: a JPEG."
  def finish(image, mask) do
    # The cut-out's soft edge: under a quarter is background, over 90% person. A cast to
    # 8 bits clips to 0–255.
    alpha =
      mask
      |> Operation.linear!([1 / 0.65], [-0.25 * 255 / 0.65])
      |> Operation.cast!(:VIPS_FORMAT_UCHAR)
      |> Operation.linear!([1 / 255], [0.0])

    image
    |> Operation.linear!([1.0], [-@grey])
    |> Operation.multiply!(alpha)
    |> Operation.linear!([1.0], [@grey])
    |> Operation.cast!(:VIPS_FORMAT_UCHAR)
    |> Image.write(:memory, suffix: ".jpg", quality: 90, strip_metadata: true)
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
