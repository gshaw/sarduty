defmodule App.Worker.CheckFileWorkerTest do
  use Web.ConnCase
  use Oban.Testing, repo: App.Repo, engine: Oban.Engines.Lite

  import App.AccountsFixtures
  import App.DataFixtures
  import Phoenix.LiveViewTest
  import Swoosh.TestAssertions

  alias App.Adapter.FileStore
  alias App.FileStoreOff
  alias App.Model.D4HFileCopy
  alias App.Model.RecordFile
  alias App.Operation.AddFiles
  alias App.Operation.CheckFile
  alias App.Operation.DeleteFile
  alias App.Repo
  alias App.Worker.CheckFileWorker

  # cspell:ignore Noor -- Noor Aziz, of the Coast Range SAR cast
  # The virus check (#1184 Part 2): a file being checked shows only to whoever added it,
  # by its name, and each of the check's answers settles it.
  setup %{conn: conn} do
    team = member_logins_team_fixture(%{name: "Coast Range SAR", files_enabled: true})
    admin = user_fixture()
    manager_fixture(team, %{email: admin.email, name: "Alex Chen"})
    cam = member_fixture(team, %{name: "Cameron Ruiz", d4h_permission: 2})
    noor = member_fixture(team, %{name: "Noor Aziz", d4h_permission: 2})
    activity = activity_fixture(team, %{title: "Swiftwater training", ref_id: "01470"})
    attendance_fixture(activity, cam)
    cam_user = user_fixture(%{email: cam.email})

    %{
      team: team,
      activity: activity,
      cam: cam,
      cam_user: cam_user,
      admin: log_in_user(conn, admin),
      as_cam: log_in_user(conn, cam_user),
      as_noor: log_in_user(conn, user_fixture(%{email: noor.email}))
    }
  end

  defp tab(ctx), do: ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}/files"
  defp overview(ctx), do: ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}"
  defp page(ctx, file), do: ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}/files/#{file.id}"

  defp route(ctx, file),
    do: ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}/files/#{file.id}/file"

  defp cams(ctx, attrs \\ %{}),
    do:
      record_file_fixture(
        ctx.activity,
        Map.merge(
          %{member_id: ctx.cam.id, added_by_user_id: ctx.cam_user.id, checking: true},
          attrs
        )
      )

  # S3's answer for each stored variant, by the key's last part: "original.jpg".
  defp answer_with(answers) do
    FileStoreOff.use_s3()
    test = self()

    Req.Test.stub(FileStore, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)

      case {conn.method, conn.query_params} do
        {"GET", %{"tagging" => _}} ->
          status = Map.get(answers, conn.path_info |> List.last())
          Plug.Conn.send_resp(conn, 200, tagging(status))

        {"PUT", _params} ->
          Plug.Conn.send_resp(conn, 200, "")

        {"DELETE", _params} ->
          send(test, {:deleted, conn.request_path})
          Plug.Conn.send_resp(conn, 204, "")
      end
    end)
  end

  defp tagging(nil), do: "<Tagging><TagSet></TagSet></Tagging>"

  defp tagging(status),
    do:
      "<Tagging><TagSet><Tag><Key>GuardDutyMalwareScanStatus</Key>" <>
        "<Value>#{status}</Value></Tag></TagSet></Tagging>"

  defp all(status), do: Map.new(~w(original.jpg show.jpg tile.jpg), &{&1, status})

  defp since(minutes_ago), do: DateTime.add(DateTime.utc_now(), -minutes_ago, :minute)

  describe "a file being checked" do
    test "shows to whoever added it on the tab by its name, and nowhere else", ctx do
      file = cams(ctx, %{name: "IMG_1.jpeg"})

      {:ok, lv, _html} = live(ctx.as_cam, tab(ctx))
      assert has_element?(lv, "#files-grid-#{file.id}", "IMG_1.jpeg")
      assert has_element?(lv, "#files-grid-#{file.id}-checking", "Checking")
      refute has_element?(lv, "#files-grid-#{file.id} a")
      refute has_element?(lv, "#files-grid-#{file.id} img")
      assert has_element?(lv, "#files-grid-#{file.id}-checking .spinner")

      {:ok, lv, _html} = live(ctx.as_cam, tab(ctx) <> "?view=list")
      assert has_element?(lv, "#files-list-#{file.id}-checking", "Checking")
      refute has_element?(lv, "#files-list-#{file.id} a")

      # Overview counts it in its link, with no photo.
      {:ok, lv, _html} = live(ctx.as_cam, overview(ctx))
      assert has_element?(lv, "#activity-files-all", "1 file")
      refute has_element?(lv, "#activity-files-#{file.id}")

      # No page and no file, for them too.
      assert_raise Ecto.NoResultsError, fn -> live(ctx.as_cam, page(ctx, file)) end
      assert_error_sent 404, fn -> get(ctx.as_cam, route(ctx, file)) end

      # Nothing of it for another member or a team admin.
      for conn <- [ctx.as_noor, ctx.admin] do
        {:ok, lv, _html} = live(conn, tab(ctx))
        assert has_element?(lv, "#files-none")
        {:ok, lv, _html} = live(conn, overview(ctx))
        refute has_element?(lv, "#activity-files")
        assert_raise Ecto.NoResultsError, fn -> live(conn, page(ctx, file)) end
      end
    end

    test "leaves Previous and Next, and can't be deleted until it's clean", ctx do
      clean = cams(ctx, %{checking: false, name: "Clean.jpeg"})
      checking = cams(ctx)

      {:ok, lv, _html} = live(ctx.as_cam, page(ctx, clean))
      assert has_element?(lv, "#file-position", "1 of 1")

      who = %{team_admin?: true, member: nil, user: nil}
      refute DeleteFile.may?(checking, who)
    end

    test "once clean, everyone who may see it does", ctx do
      file = cams(ctx)
      answer_with(all("NO_THREATS_FOUND"))

      assert CheckFile.call(file.id, since(1), DateTime.utc_now()) == :ok
      refute Repo.reload!(file).checking

      for conn <- [ctx.as_noor, ctx.admin, ctx.as_cam] do
        {:ok, lv, _html} = live(conn, tab(ctx))
        assert has_element?(lv, "#files-grid-#{file.id} a")
        refute has_element?(lv, "#files-grid-#{file.id}-checking")
        {:ok, _lv, _html} = live(conn, page(ctx, file))
      end
    end

    test "on an open tab, turns into the file once clean, and goes once refused", ctx do
      clean = cams(ctx, %{name: "Clean.jpeg"})
      refused = cams(ctx, %{name: "Virus.jpeg"})
      {:ok, lv, _html} = live(ctx.as_cam, tab(ctx))
      assert has_element?(lv, "#files-grid-#{clean.id}-checking .spinner")

      answer_with(all("NO_THREATS_FOUND"))
      reloads(lv, fn -> :ok = CheckFile.call(clean.id, since(1), DateTime.utc_now()) end)
      assert has_element?(lv, "#files-grid-#{clean.id} a", "Clean.jpeg")
      assert has_element?(lv, "#files-grid-#{refused.id}-checking")

      answer_with(all("THREATS_FOUND"))
      reloads(lv, fn -> :ok = CheckFile.call(refused.id, since(1), DateTime.utc_now()) end)
      refute has_element?(lv, "#files-grid-#{refused.id}")
    end
  end

  describe "a new file" do
    @describetag :tmp_dir
    test "is clean at once where the store has no check", ctx do
      path = Path.join(ctx.tmp_dir, "a.png")
      File.write!(path, png_fixture(60, 40))
      who = %{user: ctx.cam_user, member: ctx.cam, team_admin?: false}
      files = [%{path: path, name: "a.png"}]

      assert {:ok, %{added: 1}} =
               AddFiles.call(ctx.team, ctx.activity, who, files, false, DateTime.utc_now())

      refute Repo.one!(RecordFile).checking
    end

    test "is checking, with its check queued, where the store has one", ctx do
      config = Application.get_env(:sarduty, FileStore)
      Application.put_env(:sarduty, FileStore, Keyword.put(config, :virus_check, true))
      on_exit(fn -> Application.put_env(:sarduty, FileStore, config) end)

      path = Path.join(ctx.tmp_dir, "a.png")
      File.write!(path, png_fixture(60, 40))
      who = %{user: ctx.cam_user, member: ctx.cam, team_admin?: false}

      Oban.Testing.with_testing_mode(:manual, fn ->
        assert {:ok, %{added: 1}} =
                 AddFiles.call(
                   ctx.team,
                   ctx.activity,
                   who,
                   [%{path: path, name: "a.png"}],
                   false,
                   DateTime.utc_now()
                 )

        file = Repo.one!(RecordFile)
        assert file.checking
        assert_enqueued(worker: CheckFileWorker, args: %{file_id: file.id})
      end)
    end
  end

  describe "the check's answers" do
    test "a virus in any one variant deletes the file and emails whoever added it, once",
         ctx do
      file = cams(ctx, %{name: "IMG_9.jpeg"})
      answer_with(%{"original.jpg" => "NO_THREATS_FOUND", "show.jpg" => "THREATS_FOUND"})

      assert CheckFile.call(file.id, since(1), DateTime.utc_now()) == :ok
      refute Repo.reload(file)
      for _variant <- 1..3, do: assert_received({:deleted, _path})

      assert_email_sent(
        to: ctx.cam.email,
        subject: "SAR Duty deleted a file you added",
        text_body:
          "IMG_9.jpeg, which you added to 01470: Swiftwater training, failed the virus " <>
            "check. SAR Duty deleted it. Nobody else saw it.\n"
      )

      assert CheckFile.call(file.id, since(1), DateTime.utc_now()) == :ok
      assert_no_email_sent()
    end

    test "a file the check can't read is deleted, with the other email", ctx do
      file = cams(ctx, %{name: "Locked.jpeg"})
      answer_with(%{"original.jpg" => "UNSUPPORTED"})

      assert CheckFile.call(file.id, since(1), DateTime.utc_now()) == :ok
      refute Repo.reload(file)

      assert_email_sent(
        subject: "SAR Duty did not keep a file you added",
        text_body:
          "Locked.jpeg, which you added to 01470: Swiftwater training, could not be " <>
            "checked for viruses, so SAR Duty did not keep it. A file with a password " <>
            "cannot be checked.\n"
      )
    end

    test "a broken check, or no answer after an hour, refuses it the same way", ctx do
      broken = cams(ctx)
      answer_with(%{"original.jpg" => "FAILED"})
      assert CheckFile.call(broken.id, since(1), DateTime.utc_now()) == :ok
      refute Repo.reload(broken)
      assert_email_sent(subject: "SAR Duty did not keep a file you added")

      silent = cams(ctx)
      answer_with(%{})
      assert {:waiting, _seconds} = CheckFile.call(silent.id, since(10), DateTime.utc_now())
      assert Repo.reload!(silent).checking

      assert CheckFile.call(silent.id, since(61), DateTime.utc_now()) == :ok
      refute Repo.reload(silent)
      assert_email_sent(subject: "SAR Duty did not keep a file you added")
    end

    test "a photo with two variants clean and the third unanswered is still checking", ctx do
      file = cams(ctx)
      answer_with(%{"original.jpg" => "NO_THREATS_FOUND", "show.jpg" => "NO_THREATS_FOUND"})

      assert {:waiting, _seconds} = CheckFile.call(file.id, since(1), DateTime.utc_now())
      assert Repo.reload!(file).checking
    end

    test "a copy from D4H emails nobody; refused, it's never copied again", ctx do
      virus = cams(ctx, %{d4h_document_id: 41, added_by_user_id: nil})
      {:ok, _copy} = D4HFileCopy.record(ctx.team.id, 41)
      answer_with(all("THREATS_FOUND"))

      assert CheckFile.call(virus.id, since(1), DateTime.utc_now()) == :ok
      refute Repo.reload(virus)
      assert_no_email_sent()
      assert D4HFileCopy.copied_ids(ctx.team.id) == MapSet.new([41])
    end

    test "a copy from D4H the check never answers is copied again", ctx do
      silent = cams(ctx, %{d4h_document_id: 42, added_by_user_id: nil})
      {:ok, _copy} = D4HFileCopy.record(ctx.team.id, 42)
      answer_with(%{})

      assert CheckFile.call(silent.id, since(61), DateTime.utc_now()) == :ok
      refute Repo.reload(silent)
      assert_no_email_sent()
      assert D4HFileCopy.copied_ids(ctx.team.id) == MapSet.new()
    end
  end
end
