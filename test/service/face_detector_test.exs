defmodule Service.FaceDetectorTest do
  use ExUnit.Case, async: true

  alias Service.FaceDetector

  # YuNet's 12 outputs for a 64 px input, all empty but for one cell: `values` at stride
  # 8, row 2, column 3, as `{cls, obj, box, points}`.
  @cell 2 * 8 + 3

  defp outputs({cls, obj, box, points}) do
    for {width, value} <- [{1, [cls]}, {1, [obj]}, {4, box}, {10, points}],
        stride <- [8, 16, 32] do
      cells = List.duplicate(0.0, div(64, stride) ** 2 * width)
      cells = if stride == 8, do: put_cell(cells, @cell * width, value), else: cells
      for float <- cells, into: <<>>, do: <<float::float-32-native>>
    end
  end

  defp put_cell(cells, at, value),
    do: Enum.take(cells, at) ++ value ++ Enum.drop(cells, at + length(value))

  describe "decode/2" do
    test "reads a face's box and eyes from its cell" do
      points = [0.5, 0.25, 1.5, 0.5, 0, 0, 0, 0, 0, 0]
      cell = outputs({0.9, 0.9, [0.5, 0.5, :math.log(4), :math.log(5)], points})
      faces = FaceDetector.decode(cell, 64)

      # Column 3 and row 2 at stride 8, nudged half a cell: the centre is (28, 20), and
      # the box 32 × 40 around it.
      assert [face] = faces
      assert_in_delta face.score, 0.9, 1.0e-6
      assert_in_delta face.x, 12.0, 1.0e-4
      assert_in_delta face.y, 0.0, 1.0e-4
      assert_in_delta face.width, 32.0, 1.0e-4
      assert_in_delta face.height, 40.0, 1.0e-4
      assert face.right_eye == {28.0, 18.0}
      assert face.left_eye == {36.0, 20.0}
    end

    test "keeps only faces scored 0.8 or more" do
      # sqrt(0.8 × 0.7) is 0.75.
      cell = outputs({0.8, 0.7, [0, 0, 0, 0], List.duplicate(0, 10)})
      assert FaceDetector.decode(cell, 64) == []
    end
  end

  describe "keep/1" do
    defp face(x, width, score), do: %{x: x, y: 0, width: width, height: width, score: score}

    test "keeps the best of boxes that overlap by over 30%" do
      assert FaceDetector.keep([face(0, 100, 0.85), face(10, 100, 0.95)]) == [face(10, 100, 0.95)]
    end

    test "keeps faces that don't overlap, largest first" do
      assert FaceDetector.keep([face(0, 100, 0.9), face(200, 120, 0.85)]) ==
               [face(200, 120, 0.85), face(0, 100, 0.9)]
    end

    test "drops faces under 35% of the largest one's width" do
      assert FaceDetector.keep([face(0, 100, 0.9), face(200, 34, 0.95), face(300, 35, 0.95)]) ==
               [face(0, 100, 0.9), face(300, 35, 0.95)]
    end
  end

  test "finds the face in a generated photo, and its eyes" do
    {:ok, photo} = Image.open("test/support/fixtures/files/generated-face.jpg")
    assert [face] = FaceDetector.faces(photo)
    {right_x, _right_y} = face.right_eye
    {left_x, _left_y} = face.left_eye
    assert right_x < left_x
    assert face.x < right_x and left_x < face.x + face.width
  end
end
