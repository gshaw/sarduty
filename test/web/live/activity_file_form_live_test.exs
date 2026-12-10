defmodule Web.ActivityFileFormLiveTest do
  use Web.ConnCase

  import App.AccountsFixtures
  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.RecordFile
  alias App.Repo

  # cspell:ignore Noor -- Noor Aziz, of the Coast Range SAR cast
  # Add files (#1184): who opens it, what it refuses as each file arrives, and what Add
  # keeps.
  setup %{conn: conn} do
    team = member_logins_team_fixture(%{name: "Coast Range SAR", files_enabled: true})
    admin = user_fixture()
    manager_fixture(team, %{email: admin.email, name: "Alex Chen"})
    cam = member_fixture(team, %{name: "Cameron Ruiz", d4h_permission: 2})
    noor = member_fixture(team, %{name: "Noor Aziz", d4h_permission: 2})
    activity = activity_fixture(team, %{title: "Swiftwater training", ref_id: "01470"})
    attendance_fixture(activity, cam)

    %{
      team: team,
      activity: activity,
      cam: cam,
      admin: log_in_user(conn, admin),
      as_cam: log_in_user(conn, user_fixture(%{email: cam.email})),
      as_noor: log_in_user(conn, user_fixture(%{email: noor.email}))
    }
  end

  defp add_path(ctx), do: ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}/files/new"
  defp tab_path(ctx), do: ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}/files"

  defp pick(lv, files) do
    input =
      file_input(
        lv,
        "#files-form",
        :files,
        for(
          {name, bytes, type} <- files,
          do: %{name: name, content: bytes, type: type, size: byte_size(bytes)}
        )
      )

    for {name, _bytes, _type} <- files, do: render_upload(input, name)
    lv
  end

  # Add reads the files beside the page, then lands on the Files tab.
  defp add(lv, params \\ %{}) do
    lv |> form("#files-form") |> render_submit(params)
  end

  defp added(lv, ctx), do: assert_redirect(lv, tab_path(ctx), 5000)

  # The browser sends the form's change as files are picked.
  defp picked(lv), do: lv |> form("#files-form") |> render_change()

  describe "who opens it" do
    test "a team admin and a member who attended; a member who didn't gets not found", ctx do
      assert {:ok, _lv, _html} = live(ctx.admin, add_path(ctx))
      assert {:ok, _lv, _html} = live(ctx.as_cam, add_path(ctx))
      assert_raise Web.Status.NotFound, fn -> live(ctx.as_noor, add_path(ctx)) end
    end

    test "nobody adds to an activity D4H deleted, a team admin either", ctx do
      ctx.activity
      |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(:second))
      |> Repo.update!()

      assert_raise Web.Status.NotFound, fn -> live(ctx.admin, add_path(ctx)) end
    end

    test "nobody adds to an activity with logged time", ctx do
      chores = chore_activity_fixture(ctx.team, [60])
      path = ~p"/teams/#{ctx.team}/activities/#{chores.id}/files/new"
      assert_raise Web.Status.NotFound, fn -> live(ctx.admin, path) end
    end
  end

  describe "the page" do
    test "says what it's for, and Before you add differs for a team admin", ctx do
      {:ok, lv, _html} = live(ctx.as_cam, add_path(ctx))
      assert has_element?(lv, "#files-lead", "For Swiftwater training,")
      assert has_element?(lv, "#files-lead", "The team sees them as soon as you add them.")
      assert has_element?(lv, "#files-rules li", "Everyone on Coast Range SAR sees these files.")

      assert has_element?(
               lv,
               "#files-rules li",
               "Nothing that shows or names someone the team came to help."
             )

      assert has_element?(lv, "#files-take[data-photo-capture=environment]", "Take a photo")
      assert has_element?(lv, "#files-select", "Select files")
      assert has_element?(lv, ~s|#files-cancel[href="#{tab_path(ctx)}"]|)
      refute has_element?(lv, "#files-admins-only")

      {:ok, lv, _html} = live(ctx.admin, add_path(ctx))
      assert has_element?(lv, "#files-rules li", "unless only team admins see it.")
      assert has_element?(lv, "#files-admins-only")
    end

    test "Add with nothing picked says to select a file", ctx do
      {:ok, lv, _html} = live(ctx.as_cam, add_path(ctx))
      lv |> form("#files-form", %{}) |> render_submit()
      assert has_element?(lv, "#files-error", "Select a file to add")
    end
  end

  describe "adding" do
    test "a member's photo and PDF land on the Files tab, for every member", ctx do
      {:ok, lv, _html} = live(ctx.as_cam, add_path(ctx))

      pick(lv, [
        {"IMG_0412.jpeg", located_jpeg_fixture(80, 60), "image/jpeg"},
        {"Throw bags.pdf", pdf_fixture(2), "application/pdf"}
      ])

      assert has_element?(lv, "#files-save", "Add 2 files")
      # Forged: a member's files are for every member.
      add(lv, %{"admins_only" => "true"})

      flash = added(lv, ctx)
      assert flash["info"] == "2 files added."

      files = Repo.all(RecordFile)
      assert files |> Enum.map(& &1.name) |> Enum.sort() == ["IMG_0412.jpeg", "Throw bags.pdf"]
      assert Enum.all?(files, &(&1.member_id == ctx.cam.id and not &1.admins_only))
      assert Enum.find(files, &(&1.kind == :document)).pages == 2
    end

    test "leaving the page while it adds still adds every file and clears the upload", ctx do
      {:ok, lv, _html} = live(ctx.as_cam, add_path(ctx))
      pick(lv, [{"Throw bags.pdf", pdf_fixture(2), "application/pdf"}])
      staging = Path.join(System.tmp_dir!(), "sarduty-add-files-*")
      staged = Path.wildcard(staging)

      Process.flag(:trap_exit, true)
      lv |> form("#files-form") |> render_submit()
      [task] = Task.Supervisor.children(App.TaskSupervisor)
      ref = Process.monitor(task)
      Process.exit(lv.pid, :kill)
      assert_receive {:DOWN, ^ref, :process, ^task, :normal}, 5000

      assert [%RecordFile{name: "Throw bags.pdf"}] = Repo.all(RecordFile)
      assert Path.wildcard(staging) == staged
    end

    test "a team admin's check box sets Team admins only on each", ctx do
      {:ok, lv, _html} = live(ctx.admin, add_path(ctx))
      pick(lv, [{"Subject.png", png_fixture(40, 30), "image/png"}])
      add(lv, %{"admins_only" => "true"})

      added(lv, ctx)
      assert [%RecordFile{admins_only: true}] = Repo.all(RecordFile)
    end

    test "a file it can't read is refused by name as it arrives, and the rest go on", ctx do
      for {name, bytes, type} <- [
            {"Roster.xlsx", "PK\x03\x04 not a photo", "application/vnd.ms-excel"},
            {"Notes.pdf", "Just some words, not a PDF.", "application/pdf"}
          ] do
        {:ok, lv, _html} = live(ctx.as_cam, add_path(ctx))
        pick(lv, [{name, bytes, type}, {"Map.png", png_fixture(40, 30), "image/png"}])

        assert has_element?(lv, "#flash-error", "#{name}: Select photos or PDFs.")
        assert has_element?(lv, "#flash-error", "SAR Duty cannot read this file.")
        assert has_element?(lv, "#files-save", "Add 1 file")
      end

      {:ok, lv, _html} = live(ctx.as_cam, add_path(ctx))

      pick(lv, [
        {"Roster.xlsx", "PK\x03\x04 not a photo", "application/vnd.ms-excel"},
        {"Map.png", png_fixture(40, 30), "image/png"}
      ])

      add(lv)
      added(lv, ctx)
      assert [%RecordFile{name: "Map.jpeg"}] = Repo.all(RecordFile)
    end

    test "a file over 25 MB is refused by name", ctx do
      {:ok, lv, _html} = live(ctx.as_cam, add_path(ctx))
      big = :binary.copy("a", 25_000_001)

      input =
        file_input(lv, "#files-form", :files, [
          %{name: "Huge.pdf", content: big, type: "application/pdf", size: byte_size(big)}
        ])

      assert {:error, [[_ref, :too_large]]} = render_upload(input, "Huge.pdf")
      picked(lv)
      assert has_element?(lv, "#flash-error", "Huge.pdf: Select files under 25 MB each.")
      refute has_element?(lv, "#files-picked")
    end

    test "each file refused in one pick keeps its own text, and the rest still add", ctx do
      {:ok, lv, _html} = live(ctx.as_cam, add_path(ctx))
      big = :binary.copy("a", 25_000_001)

      input =
        file_input(lv, "#files-form", :files, [
          %{name: "Huge.pdf", content: big, type: "application/pdf", size: byte_size(big)},
          %{
            name: "Roster.xlsx",
            content: "PK\x03\x04 not a photo",
            type: "application/vnd.ms-excel"
          },
          %{name: "Notes.pdf", content: "Just some words, not a PDF.", type: "application/pdf"},
          %{name: "Map.png", content: png_fixture(40, 30), type: "image/png"}
        ])

      for name <- ["Roster.xlsx", "Notes.pdf", "Map.png"], do: render_upload(input, name)
      picked(lv)

      assert has_element?(lv, "#flash-error", "Huge.pdf: Select files under 25 MB each.")
      assert has_element?(lv, "#flash-error", "Roster.xlsx: Select photos or PDFs.")
      assert has_element?(lv, "#flash-error", "Notes.pdf: Select photos or PDFs.")

      add(lv)
      added(lv, ctx)
      assert [%RecordFile{name: "Map.jpeg"}] = Repo.all(RecordFile)
    end

    test "past 20 at once, the rest are left out", ctx do
      {:ok, lv, _html} = live(ctx.as_cam, add_path(ctx))
      bytes = png_fixture(4, 4)

      input =
        file_input(
          lv,
          "#files-form",
          :files,
          for(n <- 1..21, do: %{name: "#{n}.png", content: bytes, type: "image/png"})
        )

      render_upload(input, "1.png")
      picked(lv)
      assert has_element?(lv, "#flash-error", "Add up to 20 files at a time.")
      assert has_element?(lv, "#flash-error", "The rest were left out.")
      assert has_element?(lv, "#files-save", "Add 20 files")
    end
  end
end
