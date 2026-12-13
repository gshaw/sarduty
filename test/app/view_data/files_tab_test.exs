defmodule App.ViewData.FilesTabTest do
  use ExUnit.Case, async: true

  alias App.Model.RecordFile
  alias App.ViewData.FilesTab

  defp file(kind, admins_only \\ false), do: %RecordFile{kind: kind, admins_only: admins_only}

  describe "counts/2" do
    test "counts each kind, and Other shows only when the record has one" do
      files = [file(:photo), file(:document), file(:other), file(:other)]

      assert FilesTab.counts(files, files) ==
               %{all: 4, photos: 1, documents: 1, other: 2, other?: true}

      no_other = [file(:photo), file(:document)]
      assert %{other: 0, other?: false} = FilesTab.counts(no_other, no_other)
    end

    test "Other stays when Access leaves none of them, and reads 0" do
      files = [file(:photo), file(:other, true)]
      shown = FilesTab.by_access(files, %{access: "members"})
      assert %{all: 1, other: 0, other?: true} = FilesTab.counts(shown, files)
    end
  end

  test "?kind=other picks Other" do
    assert %{kind: "other"} = FilesTab.options(%{"kind" => "other"}, false)
  end
end
