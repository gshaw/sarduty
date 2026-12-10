defmodule Service.CleanUpTest do
  use ExUnit.Case, async: true

  # cspell:ignore numpy (the Python library the reference Clean up ran on)
  alias Service.CleanUp

  defp eyes(right, left), do: %{right_eye: right, left_eye: left}

  describe "level/1" do
    test "turns by the eyes' angle, about the point between them" do
      # The person's left eye is 10 px lower over 100 px: about 5.7° clockwise.
      face = eyes({100, 200}, {200, 210})
      assert {degrees, {150.0, 205.0}} = CleanUp.level(face)
      assert_in_delta degrees, 5.71, 0.01

      face = eyes({100, 210}, {200, 200})
      assert {degrees, _centre} = CleanUp.level(face)
      assert_in_delta degrees, -5.71, 0.01
    end

    test "leaves eyes under 1° alone, and over 30°" do
      for {left, turns?} <- [
            {{200, 201}, false},
            {{200, 260}, false},
            {{200, 202}, true},
            {{200, 257}, true}
          ] do
        face = eyes({100, 200}, left)
        assert CleanUp.level(face) != nil == turns?
      end
    end
  end

  describe "wedge/2" do
    test "crops the sides and the bottom by the turn's reach along the longer side" do
      # sin 5° × 1000 is 87.2, so 88 px go from the left, right, and bottom.
      assert CleanUp.wedge({800, 1000}, 5) == {88, 0, 624, 912}
      assert CleanUp.wedge({800, 1000}, -5) == {88, 0, 624, 912}
    end

    test "is nil when nothing would be left" do
      # sin 30° × 1000 is 500: a 600 px wide photo has nothing left between the cuts.
      assert CleanUp.wedge({600, 1000}, 30) == nil
    end
  end

  describe "face_box/3" do
    # YuNet's box: 200 px wide and 240 tall, its top at 300.
    @face %{x: 400, y: 300, width: 200, height: 240}

    test "runs from the top of the hair to the chin, and widens the box by 10%" do
      cover = List.duplicate(0.0, 220) ++ List.duplicate(0.5, 80)

      assert CleanUp.face_box(@face, cover, {1000, 1000}) == %{
               x: 0.5,
               y: (220 + 540) / 2 / 1000,
               width: 1.1 * 200 / 1000,
               height: (540 - 220) / 1000
             }
    end

    test "a row a third covered or less is not hair" do
      cover = List.duplicate(0.33, 250) ++ List.duplicate(0.34, 50)
      assert %{height: height} = CleanUp.face_box(@face, cover, {1000, 1000})
      assert_in_delta height, (540 - 250) / 1000, 1.0e-9
    end

    test "keeps the top within one face height of YuNet's box" do
      # The person fills the photo's top, so the cut-out covers every row.
      cover = List.duplicate(1.0, 300)
      assert %{height: height} = CleanUp.face_box(@face, cover, {1000, 1000})
      assert_in_delta height, 2 * 240 / 1000, 1.0e-9
    end

    test "with no hair found, guesses 0.35 of a face height above the box" do
      cover = List.duplicate(0.0, 300)
      assert %{height: height} = CleanUp.face_box(@face, cover, {1000, 1000})
      assert_in_delta height, 1.35 * 240 / 1000, 1.0e-9
    end
  end

  describe "gains/1" do
    test "moves each colour toward the person's grey" do
      assert [red, green, blue] = CleanUp.gains([100, 104, 96])
      assert_in_delta red, 1.0, 1.0e-9
      assert_in_delta green, 100 / 104, 1.0e-9
      assert_in_delta blue, 100 / 96, 1.0e-9
    end

    test "at most 8% either way, so a red jacket stays red" do
      assert CleanUp.gains([200, 100, 100]) == [0.92, 1.08, 1.08]
    end
  end

  describe "light/3" do
    defp histogram(counts) do
      Enum.map(0..255, &Map.get(counts, &1, 0))
    end

    test "stretches the person's light from its 1st to 99th percentile to 3%–97% of full" do
      # Light spread evenly from 10 to 249.
      flat = histogram(Map.new(10..249, &{&1, 10}))

      assert %{scale: [scale, scale, scale], offset: offset} =
               CleanUp.light([100, 100, 100], flat, 2000)

      low = CleanUp.percentile(flat, 1)
      high = CleanUp.percentile(flat, 99)
      assert_in_delta scale, 0.94 * 255 / (high - low), 1.0e-9
      assert_in_delta low * scale + offset, 0.03 * 255, 1.0e-9
      assert_in_delta high * scale + offset, 0.97 * 255, 1.0e-9
    end

    test "stretches at most 1.2×" do
      narrow = histogram(%{120 => 1000, 130 => 1000})
      assert %{scale: [1.2, 1.2, 1.2]} = CleanUp.light([100, 100, 100], narrow, 2000)
    end

    test "the colour gains ride on the stretch" do
      narrow = histogram(%{120 => 1000, 130 => 1000})
      assert %{scale: [red, _green, _blue]} = CleanUp.light([200, 100, 100], narrow, 2000)
      assert_in_delta red, 0.92 * 1.2, 1.0e-9
    end

    test "leaves a person under 500 pixels alone" do
      assert CleanUp.light([100, 100, 100], histogram(%{120 => 499}), 499) == nil
    end
  end

  describe "percentile/2" do
    test "interpolates between counted values, as numpy does" do
      # Ten values: 0, 1, …, 9. The 50th percentile is halfway between 4 and 5.
      counts = Enum.map(0..255, &if(&1 < 10, do: 1, else: 0))
      assert CleanUp.percentile(counts, 50) == 4.5
      assert CleanUp.percentile(counts, 0) == 0
      assert CleanUp.percentile(counts, 100) == 9
    end
  end

  describe "the pixels" do
    test "a turn keeps the photo's size, with grey where the photo was not" do
      image = Image.new!(200, 100, color: :black)
      assert {:ok, turned} = CleanUp.turn(image, 20, {100, 50})
      assert {Image.width(turned), Image.height(turned)} == {200, 100}
      assert Image.get_pixel!(turned, 0, 0) == [224, 224, 224]
      assert Image.get_pixel!(turned, 100, 50) == [0, 0, 0]
    end

    test "a turn levels a tilted line about its middle" do
      # Two dots, the right one 20 px lower over 100: turned, they sit at one height.
      image =
        200
        |> Image.new!(200, color: :black)
        |> Image.Draw.rect!(48, 88, 5, 5, color: :white)
        |> Image.Draw.rect!(148, 108, 5, 5, color: :white)

      degrees = :math.atan2(20, 100) * 180 / :math.pi()
      assert {:ok, turned} = CleanUp.turn(image, degrees, {100, 100})
      assert [left, _, _] = Image.get_pixel!(turned, 49, 100)
      assert [right, _, _] = Image.get_pixel!(turned, 151, 100)
      assert left > 128 and right > 128
    end

    test "finish puts the person on #E0E0E0 and keeps them" do
      # The left half is the person, the right half background.
      photo = Image.new!(100, 100, color: [40, 90, 160])

      mask =
        100
        |> Image.new!(100, color: 0, bands: 1)
        |> Image.Draw.rect!(0, 0, 50, 100, color: 255)

      assert {:ok, jpeg} = CleanUp.finish(photo, mask)
      cleaned = Image.from_binary!(jpeg)
      assert {Image.width(cleaned), Image.height(cleaned)} == {100, 100}

      assert [red, green, blue] = Image.get_pixel!(cleaned, 90, 50)
      assert_in_delta red, 224, 2
      assert_in_delta green, 224, 2
      assert_in_delta blue, 224, 2

      # Still blue, not grey: blue comes down at most 8% and red goes up at most 8%.
      assert [red, _green, blue] = Image.get_pixel!(cleaned, 10, 50)
      assert blue - red > 60
    end

    test "the mask is the cut-out's alpha, and only a cut-out of the photo's size has one" do
      cut =
        20
        |> Image.new!(10, color: [0, 0, 230])
        |> Image.add_alpha!(128)
        |> Image.write!(:memory, suffix: ".png")

      assert {:ok, mask} = CleanUp.mask(cut, {20, 10})
      assert Image.get_pixel!(mask, 5, 5) == [128]

      opaque = 20 |> Image.new!(10, color: [0, 0, 230]) |> Image.write!(:memory, suffix: ".png")
      assert CleanUp.mask(opaque, {20, 10}) == {:error, :no_cut_out}
      assert CleanUp.mask(cut, {40, 20}) == {:error, :no_cut_out}
    end

    test "cover is the share of the face's columns the cut-out covers, row by row" do
      mask =
        100
        |> Image.new!(100, color: 0, bands: 1)
        |> Image.Draw.rect!(20, 10, 30, 90, color: 255)

      face = %{x: 20, y: 40, width: 60, height: 50}
      assert cover = CleanUp.cover(mask, face)
      assert length(cover) == 40
      assert Enum.at(cover, 9) == 0.0
      assert_in_delta Enum.at(cover, 10), 0.5, 1.0e-9
    end
  end
end
