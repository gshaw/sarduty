defmodule Service.ImageTest do
  use ExUnit.Case, async: true

  import App.DataFixtures, only: [png_fixture: 2]

  alias Vix.Vips.MutableImage
  alias Vix.Vips.Operation

  # The PNG signature, so a JPEG passed through unchanged would fail.
  @png_signature <<137, 80, 78, 71, 13, 10, 26, 10>>

  defp size({:ok, png}) do
    assert binary_part(png, 0, 8) == @png_signature
    image = Image.from_binary!(png)
    {Image.width(image), Image.height(image)}
  end

  test "crops a photo to a square at its shorter side" do
    for {width, height, side} <- [{640, 480, 480}, {300, 400, 300}, {200, 200, 200}] do
      photo = png_fixture(width, height)
      assert size(Service.Image.square(photo)) == {side, side}
    end
  end

  test "a big photo is scaled down to the limit" do
    photo = png_fixture(1600, 1200)
    assert size(Service.Image.square(photo, 660)) == {660, 660}
  end

  test "pads a tall or wide logo to a square instead of cutting it" do
    tall = png_fixture(1500, 1740)
    wide = png_fixture(800, 504)
    assert size(Service.Image.pad_square(tall, 660)) == {660, 660}
    assert size(Service.Image.pad_square(wide, 180, margin: 0.1)) == {180, 180}
  end

  test "pads with transparency, even around a JPEG" do
    jpeg = 100 |> Image.new!(50, color: :white) |> Image.write!(:memory, suffix: ".jpg")
    {:ok, png} = Service.Image.pad_square(jpeg, 100)
    padded = Image.from_binary!(png)

    assert Image.has_alpha?(padded)
    assert [_r, _g, _b, 0] = Image.get_pixel!(padded, 0, 0)
  end

  test "turns a JPEG into a PNG" do
    jpeg = 100 |> Image.new!(50) |> Image.write!(:memory, suffix: ".jpg")
    assert size(Service.Image.png(jpeg, 480)) == {100, 50}
  end

  test "centers the photo in a wide banner" do
    photo = png_fixture(640, 480)
    assert size(Service.Image.banner(photo, 1032, 336, "#1c2d42")) == {1032, 336}
  end

  test "says so when the bytes aren't an image" do
    assert {:error, _} = Service.Image.square("not an image")
    assert {:error, _} = Service.Image.jpeg("not an image", 1200)
  end

  # cspell:ignore scrgb uhdrsave -- libvips names
  # An iPhone HDR photo: a JPEG with an ISO 21496-1 gain map whose colour space isn't the
  # photo's (gainmap-use-base-cg 0), as Apple's are. libvips failed to write it once resized.
  defp hdr_photo_fixture(width, height) do
    {:ok, hdr} = width |> Image.new!(height, color: :steelblue) |> Image.to_colorspace(:scrgb)
    {:ok, brighter} = Operation.linear(hdr, [3.0], [0.0])
    # Older libvips has no uhdrsave, and a direct call fails the build there.
    # credo:disable-for-next-line Credo.Check.Refactor.Apply
    {:ok, ultra_hdr} = apply(Operation, :uhdrsave_buffer, [brighter])

    {:ok, apple} =
      ultra_hdr
      |> Image.from_binary!()
      |> Image.mutate(&MutableImage.set(&1, "gainmap-use-base-cg", :gint, 0))

    Image.write!(apple, :memory, suffix: ".jpg", strip_metadata: false)
  end

  # libvips reads and writes gain maps from 8.18. CI builds against Ubuntu's older libvips,
  # which can't make this photo.
  @makes_hdr Code.ensure_loaded?(Operation) and function_exported?(Operation, :uhdrsave_buffer, 1)
  @tag skip: not @makes_hdr && "libvips before 8.18"
  test "every shape takes an iPhone HDR photo" do
    photo = hdr_photo_fixture(1000, 1000)
    assert {:ok, names} = photo |> Image.from_binary!() |> Vix.Vips.Image.header_field_names()
    assert "gainmap-use-base-cg" in names

    assert {:ok, <<0xFF, 0xD8, _rest::binary>> = jpeg} = Service.Image.jpeg(photo, 400)
    image = Image.from_binary!(jpeg)
    assert {Image.width(image), Image.height(image)} == {400, 400}

    assert size(Service.Image.square(photo, 300)) == {300, 300}
    assert size(Service.Image.png(photo, 480)) == {480, 480}
    assert size(Service.Image.pad_square(photo, 180)) == {180, 180}
    assert size(Service.Image.banner(photo, 1032, 336, "#1c2d42")) == {1032, 336}
  end

  describe "jpeg/2" do
    # cspell:ignore gint -- libvips's integer type
    test "turns a photo the way the camera held it, then shrinks it" do
      # 3000 × 1500 as stored, with EXIF orientation 6: the camera was turned a quarter.
      {:ok, sideways} =
        3000
        |> Image.new!(1500, color: :steelblue)
        |> Image.mutate(&MutableImage.set(&1, "orientation", :gint, 6))

      jpeg = Image.write!(sideways, :memory, suffix: ".jpg", strip_metadata: false)

      assert {:ok, <<0xFF, 0xD8, _rest::binary>> = upright} = Service.Image.jpeg(jpeg, 1200)
      image = Image.from_binary!(upright)
      assert {Image.width(image), Image.height(image)} == {600, 1200}
      assert {:error, _no_exif} = Image.exif(image)
    end

    test "a small photo keeps its size" do
      {:ok, jpeg} = 40 |> png_fixture(30) |> Service.Image.jpeg(1200)
      image = Image.from_binary!(jpeg)
      assert {Image.width(image), Image.height(image)} == {40, 30}
    end
  end
end
