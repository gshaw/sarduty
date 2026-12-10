defmodule App.Operation.AddFilesStoreTest do
  # Changes the file store's config, so not async (App.FileStoreOff).
  use App.DataCase, async: false

  import App.AccountsFixtures
  import App.DataFixtures

  alias App.Adapter.FileStore
  alias App.Model.Activity
  alias App.Model.RecordFile
  alias App.Operation.AddFiles

  # A row is saved only after the store took its files (#1184): a store that refuses
  # leaves no row, and what it did take is deleted.
  @tag :tmp_dir
  test "a store that refuses leaves no row and no stored file", %{tmp_dir: dir} do
    team = team_fixture(%{files_enabled: true})
    activity = team |> activity_fixture() |> Activity.put_logged_minutes()
    who = %{user: user_fixture(), member: nil, team_admin?: true}
    path = Path.join(dir, "a")
    File.write!(path, png_fixture(60, 40))

    App.FileStoreOff.use_s3()
    test = self()

    # The first file of the photo goes in; the second is refused.
    Req.Test.stub(FileStore, fn conn ->
      send(test, {conn.method, conn.request_path})

      case conn.method do
        "PUT" ->
          if Process.get(:put?) do
            Plug.Conn.send_resp(conn, 500, "")
          else
            Process.put(:put?, true)
            Plug.Conn.send_resp(conn, 200, "")
          end

        "DELETE" ->
          Plug.Conn.send_resp(conn, 204, "")
      end
    end)

    assert {:ok, %{added: 0, unsaved: ["a.png"]}} =
             AddFiles.call(
               team,
               activity,
               who,
               [%{path: path, name: "a.png"}],
               false,
               DateTime.utc_now()
             )

    assert Repo.all(RecordFile) == []
    assert_received {"PUT", "/teams/" <> put}
    assert_received {"DELETE", "/teams/" <> ^put}
  end
end
