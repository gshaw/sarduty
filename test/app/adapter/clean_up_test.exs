defmodule App.Adapter.CleanUpTest do
  # Not async: the mode is the app's config.
  use ExUnit.Case

  import App.DataFixtures, only: [png_fixture: 2]

  alias App.Adapter.CleanUp
  alias App.CleanUpStandIn

  # Clean up's adapter (#1031, #1181): off unless config says otherwise, Cloudflare's
  # Worker for the real one, and a stand-in for dev and tests.
  defp size(bytes) do
    image = Image.from_binary!(bytes)
    {Image.width(image), Image.height(image)}
  end

  test "off by default: not available, and a call does nothing" do
    refute CleanUp.available?()
    assert 800 |> png_fixture(600) |> CleanUp.call(:member) == {:error, :off}
  end

  test "the stand-in cuts a centred square and reports 1 face, where the oval is" do
    CleanUpStandIn.turn_on()
    assert CleanUp.available?()

    # Red, white, red: the middle square of a wide photo is the white.
    red = Image.new!(300, 300, color: :red)
    {:ok, joined} = Image.join([red, Image.new!(300, 300, color: :white), red], across: 3)
    wide = Image.write!(joined, :memory, suffix: ".jpg")

    assert {:ok, %{bytes: cleaned, faces: 1, face: face}} = CleanUp.call(wide, :member)
    assert size(cleaned) == {300, 300}
    assert [red, green, blue] = cleaned |> Image.from_binary!() |> Image.average!()
    assert red > 250 and green > 250 and blue > 250
    assert face == %{x: 0.5, y: 0.4, width: 0.42, height: 0.52}

    assert {:ok, %{bytes: tall}} = 600 |> png_fixture(800) |> CleanUp.call(:member)
    assert size(tall) == {600, 600}
  end

  test "the stand-in says so when it cannot read the photo" do
    CleanUpStandIn.turn_on()
    assert {:error, _reason} = CleanUp.call("not a photo", :member)
  end

  test "it gives up when the answer takes too long" do
    CleanUpStandIn.turn_on(
      timeout: 20,
      answer: fn _jpeg, :member ->
        Process.sleep(5_000)
        CleanUpStandIn.found(1)
      end
    )

    assert 10 |> png_fixture(10) |> CleanUp.call(:member) == {:error, :timeout}
  end

  test "an answer that crashes is an error, not the caller's crash" do
    CleanUpStandIn.turn_on(answer: fn _jpeg, :member -> raise "no function" end)
    assert {:error, %RuntimeError{message: "no function"}} = CleanUp.call("jpeg", :member)
  end

  describe "Cloudflare" do
    setup do
      original = Application.get_env(:sarduty, CleanUp, [])

      Application.put_env(
        :sarduty,
        CleanUp,
        Keyword.merge(original, mode: :cloudflare, url: "https://clean-up.test/", key: "test-key")
      )

      on_exit(fn -> Application.put_env(:sarduty, CleanUp, original) end)
    end

    # The Worker's answer: the photo it was sent, as a PNG, transparent on its right half.
    # The adapter calls it from its own process, so it tells `test` what it was sent.
    defp cut_out(conn, test) do
      {:ok, jpeg, conn} = Plug.Conn.read_body(conn, length: 20_000_000)
      send(test, {:sent, Plug.Conn.get_req_header(conn, "authorization"), jpeg})
      photo = Image.from_binary!(jpeg)
      {width, height} = {Image.width(photo), Image.height(photo)}

      alpha =
        width
        |> Image.new!(height, color: 0, bands: 1)
        |> Image.Draw.rect!(0, 0, div(width, 2), height, color: 255)

      png = photo |> Image.add_alpha!(alpha) |> Image.write!(:memory, suffix: ".png")

      conn
      |> Plug.Conn.put_resp_content_type("image/png")
      |> Plug.Conn.send_resp(200, png)
    end

    test "levels the eyes, sends the photo with the key, and puts the person on grey" do
      test = self()
      Req.Test.stub(CleanUp, &cut_out(&1, test))
      # A generated face, 400 px square, its eyes 8.5° off level.
      jpeg = File.read!("test/support/fixtures/files/generated-face.jpg")

      assert {:ok, %{bytes: cleaned, faces: 1, face: face}} = CleanUp.call(jpeg, :member)
      assert_received {:sent, ["Bearer test-key"], sent}

      # Turned, its corners cropped off the sides and bottom: ceil(sin 8.5° × 400) is 60.
      assert size(sent) == {280, 340}
      assert size(cleaned) == {280, 340}

      # Where the Worker cut the background, the grey.
      assert [224, 224, 224] = cleaned |> Image.from_binary!() |> Image.get_pixel!(270, 20)

      assert face.x > 0.4 and face.x < 0.6
      assert face.width > 0.5 and face.width < 1.0
      assert face.y - face.height / 2 >= 0
    end

    test "counts the faces in the photo as taken, though the turn crops one off" do
      test = self()
      Req.Test.stub(CleanUp, &cut_out(&1, test))
      face = Image.open!("test/support/fixtures/files/generated-face.jpg")

      # The tilted face, and a smaller one at the right edge, inside the turn's crop.
      jpeg =
        800
        |> Image.new!(400, color: [200, 200, 200])
        |> Image.compose!(face, x: 200, y: 0)
        |> Image.compose!(Image.thumbnail!(face, 180), x: 640, y: 110)
        |> Image.flatten!()
        |> Image.write!(:memory, suffix: ".jpg")

      assert {:ok, %{faces: 2, face: %{}}} = CleanUp.call(jpeg, :member)
      assert_received {:sent, _key, sent}
      assert {696, _height} = size(sent)
    end

    test "a photo with no face is cut out as it is, and says so" do
      test = self()
      Req.Test.stub(CleanUp, &cut_out(&1, test))
      jpeg = 300 |> Image.new!(200, color: :steelblue) |> Image.write!(:memory, suffix: ".jpg")

      assert {:ok, %{bytes: cleaned, faces: 0, face: nil}} = CleanUp.call(jpeg, :member)
      assert_received {:sent, ["Bearer test-key"], _sent}
      assert size(cleaned) == {300, 200}
    end

    test "an error from the Worker is an error" do
      Req.Test.stub(CleanUp, &Plug.Conn.send_resp(&1, 401, "No"))
      jpeg = 300 |> Image.new!(200, color: :steelblue) |> Image.write!(:memory, suffix: ".jpg")
      assert CleanUp.call(jpeg, :member) == {:error, {:cut_out, 401}}
    end
  end
end
