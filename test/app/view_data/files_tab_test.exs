defmodule App.ViewData.FilesTabTest do
  use ExUnit.Case, async: true

  alias App.Model.RecordFile
  alias App.ViewData.FilesTab

  defp file(id, admins_only),
    do: %RecordFile{
      id: id,
      name: "#{id}.jpeg",
      admins_only: admins_only,
      inserted_at: DateTime.add(~U[2026-12-02 03:00:00Z], id, :minute)
    }

  describe "shown/3" do
    test "Access leaves the files every member sees, or only team admins' ones, newest first" do
      files = [file(1, false), file(2, true), file(3, false)]

      ids = fn access ->
        files
        |> FilesTab.shown(%{sort: "added-", access: access, view: :grid}, %{})
        |> Enum.map(& &1.id)
      end

      assert ids.(nil) == [3, 2, 1]
      assert ids.("members") == [3, 1]
      assert ids.("admins") == [2]
    end
  end

  test "the tab takes no kind, and leaves it out of its address" do
    options = FilesTab.options(%{"kind" => "photos", "view" => "list"}, false)
    refute Map.has_key?(options, :kind)
    assert FilesTab.query(options) == [view: :list]
  end
end
