defmodule App.Adapter.CleanUpTest do
  # Not async: the mode is the app's config.
  use ExUnit.Case

  import App.DataFixtures, only: [png_fixture: 2]

  alias App.Adapter.CleanUp
  alias App.CleanUpStandIn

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

  describe "the headshot service" do
    setup do
      original = Application.get_env(:sarduty, CleanUp, [])

      Application.put_env(
        :sarduty,
        CleanUp,
        Keyword.merge(original, mode: :headshot, url: "https://headshot.test/", key: "test-key")
      )

      on_exit(fn -> Application.put_env(:sarduty, CleanUp, original) end)
    end

    @headshot "a headshot"

    # The service's answer, as headshot.gshaw.ca gave it for the generated face. The
    # adapter calls it from its own process, so it tells `test` what it was sent.
    defp answer(conn, test, faces, face) do
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:sent, Plug.Conn.get_req_header(conn, "authorization"), body})

      Req.Test.json(conn, %{
        jpeg: Base.encode64(@headshot),
        width: 400,
        height: 340,
        faces: faces,
        face: face,
        turned: 8.5
      })
    end

    @face %{"x" => 0.553, "y" => 0.549, "width" => 0.619, "height" => 1.098}

    test "sends the photo with the key, and maps the answer" do
      test = self()
      Req.Test.stub(CleanUp, &answer(&1, test, 1, @face))

      assert CleanUp.call("a photo", :member) ==
               {:ok,
                %{
                  bytes: @headshot,
                  faces: 1,
                  face: %{x: 0.553, y: 0.549, width: 0.619, height: 1.098}
                }}

      assert_received {:sent, ["Bearer test-key"], "a photo"}
    end

    test "no face and 2 faces pass through, for the warnings" do
      test = self()
      Req.Test.stub(CleanUp, &answer(&1, test, 0, nil))
      assert {:ok, %{bytes: @headshot, faces: 0, face: nil}} = CleanUp.call("a photo", :member)

      Req.Test.stub(CleanUp, &answer(&1, test, 2, @face))
      assert {:ok, %{faces: 2, face: %{x: 0.553}}} = CleanUp.call("a photo", :member)
    end

    test "a 401 or a 5xx is an error" do
      for status <- [401, 500, 502] do
        Req.Test.stub(CleanUp, &Req.Test.json(Plug.Conn.put_status(&1, status), %{error: "no"}))
        assert CleanUp.call("a photo", :member) == {:error, {:headshot, status}}
      end
    end

    test "an answer that isn't a headshot is an error" do
      Req.Test.stub(CleanUp, &Req.Test.json(&1, %{error: "failed"}))
      assert {:error, %FunctionClauseError{}} = CleanUp.call("a photo", :member)
    end
  end
end
