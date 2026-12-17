defmodule App.Operation.RenameFileTest do
  use ExUnit.Case, async: true

  alias App.Operation.RenameFile

  describe "split/1" do
    test "the ending is what follows the last dot, as it was typed" do
      assert RenameFile.split("dac-hs1-en-operating-guide-english.pdf") ==
               {"dac-hs1-en-operating-guide-english", ".pdf"}

      assert RenameFile.split("scan.v2.PDF") == {"scan.v2", ".PDF"}
    end

    test "a name with no ending, only an ending, or a dot in its words has none" do
      for name <- ["Manual", ".pdf", "Rev. 2 manual"],
          do: assert(RenameFile.split(name) == {name, ""})
    end
  end

  describe "plan/2" do
    test "keeps the ending, whatever is typed" do
      assert RenameFile.plan("dac-hs1.pdf", "HeartStart manual") == {:ok, "HeartStart manual.pdf"}
      assert RenameFile.plan("dac-hs1.pdf", "  HeartStart  ") == {:ok, "HeartStart.pdf"}
      assert RenameFile.plan("dac-hs1.pdf", "HeartStart.docx") == {:ok, "HeartStart.docx.pdf"}
      assert RenameFile.plan("Manual", "HeartStart manual") == {:ok, "HeartStart manual"}
    end

    test "an ending typed too, in any case, counts once" do
      assert RenameFile.plan("dac-hs1.pdf", "HeartStart.PDF") == {:ok, "HeartStart.pdf"}
      assert RenameFile.plan("IMG_4127.jpeg", "Café.jpeg") == {:ok, "Café.jpeg"}
    end

    test "a blank name is refused, and so is the ending alone" do
      for typed <- ["", "   ", ".pdf", " .pdf "],
          do: assert(RenameFile.plan("dac-hs1.pdf", typed) == {:error, :blank})
    end
  end
end
