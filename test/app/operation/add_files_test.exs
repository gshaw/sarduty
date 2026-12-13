defmodule App.Operation.AddFilesTest do
  use App.DataCase, async: true

  import App.AccountsFixtures
  import App.DataFixtures

  alias App.Adapter.FileStore
  alias App.Model.Activity
  alias App.Model.RecordFile
  alias App.Operation.AddFiles

  # Adding files to an activity (#1184): who may, and what is kept of each file.

  describe "check/2, who may add" do
    # An exercise with no logged time.
    defp activity(attrs \\ %{}) do
      struct!(
        %Activity{
          activity_kind: "exercise",
          started_at: ~U[2026-11-04 17:00:00Z],
          finished_at: ~U[2026-11-04 19:00:00Z]
        },
        attrs
      )
    end

    @member %{team_admin?: false, attended?: true}
    @absent %{team_admin?: false, attended?: false}
    @team_admin %{team_admin?: true, attended?: false}

    test "a member who attended adds, to an exercise, an event, or an incident" do
      for kind <- ~w(exercise event incident),
          do: assert(%{activity_kind: kind} |> activity() |> AddFiles.check(@member) == :ok)
    end

    test "a member who did not attend does not" do
      assert AddFiles.check(activity(), @absent) == {:error, :not_attended}
    end

    test "a team admin adds to a past activity and a coming one, attended or not" do
      coming = activity(%{started_at: ~U[2099-11-05 17:00:00Z]})

      assert AddFiles.check(activity(), @team_admin) == :ok
      assert AddFiles.check(coming, @team_admin) == :ok
      # Signed up for a coming one is not attended, as Attendance.attended/2 counts it.
      assert AddFiles.check(coming, @absent) == {:error, :not_attended}
    end

    test "nobody adds to an activity with logged time, such as chores" do
      chores = activity(%{activity_kind: "event", logged_minutes: 90})

      for who <- [@member, @team_admin],
          do: assert(AddFiles.check(chores, who) == {:error, :kind})
    end

    test "nobody adds to a deleted activity" do
      deleted = activity(%{deleted_at: ~U[2026-11-04 17:30:00Z]})

      for who <- [@member, @team_admin],
          do: assert(AddFiles.check(deleted, who) == {:error, :deleted})
    end

    test "only a team admin adds to an equipment item (#1184 Part 3)" do
      item = %App.Model.EquipmentItem{}
      assert AddFiles.check(item, @team_admin) == :ok

      for who <- [@member, @absent],
          do: assert(AddFiles.check(item, who) == {:error, :not_team_admin})
    end
  end

  describe "call/6" do
    setup do
      team = team_fixture(%{files_enabled: true})
      member = member_fixture(team)
      activity = team |> activity_fixture() |> Activity.put_logged_minutes()
      attendance_fixture(activity, member)
      now = DateTime.utc_now()
      who = %{user: user_fixture(), member: member, team_admin?: false}
      %{team: team, member: member, activity: activity, who: who, now: now}
    end

    # A file on disk, as the page holds an upload.
    defp upload(dir, name, bytes) do
      path = Path.join(dir, "#{System.unique_integer([:positive])}")
      File.write!(path, bytes)
      %{path: path, name: name}
    end

    @tag :tmp_dir
    test "a HEIC-named photo keeps three JPEGs with no location data, named .jpeg", ctx do
      files = [upload(ctx.tmp_dir, "IMG_4127.HEIC", located_jpeg_fixture(800, 600))]

      assert {:ok, %{added: 1, unread: [], unsaved: []} = result} =
               AddFiles.call(ctx.team, ctx.activity, ctx.who, files, false, ctx.now)

      assert AddFiles.result_text(result) == {:info, "1 file added."}

      file = Repo.one!(RecordFile)
      assert file.name == "IMG_4127.jpeg"
      assert file.kind == :photo
      assert file.content_type == "image/jpeg"
      assert {file.width, file.height} == {800, 600}
      assert file.member_id == ctx.member.id
      assert file.added_by_user_id == ctx.who.user.id
      refute file.admins_only

      kept = record_file_bytes(file)
      assert length(kept) == 3

      for {:ok, bytes} <- kept do
        assert <<0xFF, 0xD8, 0xFF, _rest::binary>> = bytes
        refute bytes =~ "Exif"
        refute bytes =~ "Canon"
      end

      for {_variant, key} <- RecordFile.keys(file),
          do: assert(String.starts_with?(key, "teams/#{ctx.team.id}/files/"))
    end

    @tag :tmp_dir
    test "a PDF keeps its bytes, a picture of its first page, and its page count", ctx do
      pdf = pdf_fixture(2)
      files = [upload(ctx.tmp_dir, "Near miss notes.pdf", pdf)]

      assert {:ok, %{added: 1}} =
               AddFiles.call(ctx.team, ctx.activity, ctx.who, files, false, ctx.now)

      file = Repo.one!(RecordFile)
      assert file.name == "Near miss notes.pdf"
      assert file.kind == :document
      assert file.pages == 2
      assert file.size == byte_size(pdf)
      assert file.preview
      assert {:ok, ^pdf} = file |> RecordFile.key(:original) |> FileStore.get()

      assert {:ok, <<0x89, "PNG", _rest::binary>>} =
               file |> RecordFile.key(:tile) |> FileStore.get()
    end

    @tag :tmp_dir
    test "a PDF SAR Duty can't draw or count is still added, without them", ctx do
      broken = "%PDF-1.7\nnot really a PDF"
      files = [upload(ctx.tmp_dir, "Locked.pdf", broken)]

      assert {:ok, %{added: 1}} =
               AddFiles.call(ctx.team, ctx.activity, ctx.who, files, false, ctx.now)

      file = Repo.one!(RecordFile)
      refute file.preview
      assert file.pages == nil
      assert RecordFile.variants(file) == [:original]
      assert record_file_bytes(file) == [{:ok, broken}]
    end

    @tag :tmp_dir
    test "any type is added, kept as it came, a document or other by its name", ctx do
      files = [
        upload(ctx.tmp_dir, "Sign-in sheet.xlsx", "PK\x03\x04 a spreadsheet"),
        upload(ctx.tmp_dir, "notes.pdf", "a text file named .pdf"),
        upload(ctx.tmp_dir, "Track.zip", "PK\x03\x04 a zip")
      ]

      assert {:ok, %{added: 3, unread: [], unsaved: []}} =
               AddFiles.call(ctx.team, ctx.activity, ctx.who, files, false, ctx.now)

      files = RecordFile |> Repo.all() |> Map.new(&{&1.name, &1})
      assert files["Sign-in sheet.xlsx"].kind == :document
      assert files["notes.pdf"].kind == :other
      assert files["Track.zip"].kind == :other

      for {_name, file} <- files do
        assert file.content_type == "application/octet-stream"
        refute file.preview
        assert RecordFile.variants(file) == [:original]
        assert {:ok, _bytes} = file |> RecordFile.key(:original) |> FileStore.get()
        assert RecordFile.key(file, :original) =~ ~r{/original\.bin$}
      end

      assert files["Track.zip"] |> RecordFile.key(:original) |> FileStore.get() ==
               {:ok, "PK\x03\x04 a zip"}
    end

    @tag :tmp_dir
    test "a team admin's send with Team admins only sets every file; a member's never", ctx do
      team_admin = %{ctx.who | team_admin?: true, member: nil}

      two = [
        upload(ctx.tmp_dir, "a.png", png_fixture(60, 40)),
        upload(ctx.tmp_dir, "b.pdf", pdf_fixture())
      ]

      assert {:ok, %{added: 2}} =
               AddFiles.call(ctx.team, ctx.activity, team_admin, two, true, ctx.now)

      assert RecordFile |> Repo.all() |> Enum.all?(& &1.admins_only)

      Repo.delete_all(RecordFile)
      one = [upload(ctx.tmp_dir, "c.png", png_fixture(60, 40))]

      assert {:ok, %{added: 1}} =
               AddFiles.call(ctx.team, ctx.activity, ctx.who, one, true, ctx.now)

      refute Repo.one!(RecordFile).admins_only
    end

    @tag :tmp_dir
    test "refuses more than 20 files, and no file", ctx do
      file = upload(ctx.tmp_dir, "a.png", png_fixture(60, 40))
      call = &AddFiles.call(ctx.team, ctx.activity, ctx.who, &1, false, ctx.now)

      assert file |> List.duplicate(21) |> call.() == {:error, :too_many}
      assert call.([]) == {:error, :none}
      assert Repo.all(RecordFile) == []
    end

    @tag :tmp_dir
    test "asks who may add again: a member who did not attend adds nothing", ctx do
      absent = %{ctx.who | member: member_fixture(ctx.team)}
      files = [upload(ctx.tmp_dir, "a.png", png_fixture(60, 40))]

      assert AddFiles.call(ctx.team, ctx.activity, absent, files, false, ctx.now) ==
               {:error, :not_attended}

      # Another team's member who attended their own activity does not count here.
      other = team_fixture(%{files_enabled: true})
      stranger = member_fixture(other)
      attendance_fixture(activity_fixture(other), stranger)

      assert AddFiles.call(
               ctx.team,
               ctx.activity,
               %{ctx.who | member: stranger},
               files,
               false,
               ctx.now
             ) ==
               {:error, :not_attended}

      assert Repo.all(RecordFile) == []
    end

    @tag :tmp_dir
    test "a team with Files off adds nothing", ctx do
      team = ctx.team |> Ecto.Changeset.change(files_enabled: false) |> Repo.update!()
      files = [upload(ctx.tmp_dir, "a.png", png_fixture(60, 40))]

      assert AddFiles.call(team, ctx.activity, ctx.who, files, false, ctx.now) == {:error, :off}
    end

    # The page holds the team and the activity as they were when it opened.
    @tag :tmp_dir
    test "reads the team and the activity as they are now, not as the page opened", ctx do
      files = [upload(ctx.tmp_dir, "a.png", png_fixture(60, 40))]
      ctx.team |> Ecto.Changeset.change(files_enabled: false) |> Repo.update!()

      assert AddFiles.call(ctx.team, ctx.activity, ctx.who, files, false, ctx.now) ==
               {:error, :off}

      ctx.team |> Repo.reload!() |> Ecto.Changeset.change(files_enabled: true) |> Repo.update!()

      ctx.activity
      |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(:second))
      |> Repo.update!()

      assert AddFiles.call(ctx.team, ctx.activity, ctx.who, files, false, ctx.now) ==
               {:error, :deleted}

      assert Repo.all(RecordFile) == []
    end
  end

  describe "may_add?/4" do
    test "a member who attended, a team admin, and nobody else" do
      team = team_fixture(%{files_enabled: true})
      attended = member_fixture(team)
      absent = member_fixture(team)
      activity = team |> activity_fixture() |> Activity.put_logged_minutes()
      attendance_fixture(activity, attended)
      attendance_fixture(activity, absent, %{status: "absent"})
      now = DateTime.utc_now()
      may? = &AddFiles.may_add?(team, &1, &2, now)

      assert may?.(activity, %{team_admin?: false, member: attended})
      refute may?.(activity, %{team_admin?: false, member: absent})
      refute may?.(activity, %{team_admin?: false, member: nil})
      assert may?.(activity, %{team_admin?: true, member: nil})

      # Signed up for a coming one: not attended yet.
      coming =
        team
        |> activity_fixture(%{
          started_at: DateTime.add(now, 2, :day),
          finished_at: DateTime.add(now, 3, :day)
        })
        |> Activity.put_logged_minutes()

      attendance_fixture(coming, attended)
      refute may?.(coming, %{team_admin?: false, member: attended})
      assert may?.(coming, %{team_admin?: true, member: nil})

      chores = team |> chore_activity_fixture([60]) |> Activity.put_logged_minutes()
      refute may?.(chores, %{team_admin?: true, member: nil})
    end

    test "nobody on a team with Files off" do
      team = team_fixture()
      activity = team |> activity_fixture() |> Activity.put_logged_minutes()

      refute AddFiles.may_add?(
               team,
               activity,
               %{team_admin?: true, member: nil},
               DateTime.utc_now()
             )
    end
  end

  describe "result_text/1" do
    test "says what was added, and what was left out" do
      assert AddFiles.result_text(%{added: 4, unread: [], unsaved: []}) ==
               {:info, "4 files added."}

      assert AddFiles.result_text(%{added: 2, unread: [], unsaved: ["Map.png"]}) ==
               {:error, "2 files added. Map.png did not save. Add it again."}

      assert AddFiles.result_text(%{added: 1, unread: [], unsaved: ["a.png", "b.pdf"]}) ==
               {:error, "1 file added. a.png and b.pdf did not save. Add them again."}

      assert AddFiles.result_text(%{added: 0, unread: ["Scan.heic"], unsaved: []}) ==
               {:error, "No files added. SAR Duty cannot read Scan.heic."}
    end
  end
end
