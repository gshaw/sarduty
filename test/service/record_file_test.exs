defmodule Service.RecordFileTest do
  use ExUnit.Case, async: true

  describe "kind/2" do
    test "a photo and a PDF by their contents, the rest by the name's ending" do
      assert Service.RecordFile.kind(:image, "notes.xlsx") == :photo
      assert Service.RecordFile.kind(:heic, "IMG_1.HEIC") == :photo
      assert Service.RecordFile.kind(:pdf, "scan") == :document
      assert Service.RecordFile.kind(:unknown, "Sign-in sheet.XLSX") == :document
      assert Service.RecordFile.kind(:unknown, "Budget.numbers") == :document
      assert Service.RecordFile.kind(:unknown, "notes.pdf") == :other
      assert Service.RecordFile.kind(:unknown, "Track.gpx") == :other
      assert Service.RecordFile.kind(:unknown, "README") == :other
    end
  end

  describe "prepare/2" do
    test "keeps any other file as it came, to download" do
      assert {:ok, prepared} = Service.RecordFile.prepare("PK\x03\x04 a zip", "Track.zip")

      assert %{
               kind: :other,
               name: "Track.zip",
               content_type: "application/octet-stream",
               size: 10,
               files: %{original: "PK\x03\x04 a zip"}
             } = prepared

      assert Service.RecordFile.check("PK\x03\x04 a zip") == :ok
    end
  end
end
