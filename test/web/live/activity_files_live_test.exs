defmodule Web.ActivityFilesLiveTest do
  use Web.ConnCase

  import App.AccountsFixtures
  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Adapter.FileStore
  alias App.Model.Activity
  alias App.Model.Attendance
  alias App.Model.RecordFile
  alias App.Model.Trip
  alias App.Operation.DeleteFile
  alias App.Operation.SetFileAccess
  alias App.Repo

  # An activity's files (#1184): the Files tab, a file's page, the file route, and
  # Overview's photos, for a team admin, a member who added files, and one who didn't.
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
      noor: noor,
      admin: log_in_user(conn, admin),
      as_cam: log_in_user(conn, user_fixture(%{email: cam.email})),
      as_noor: log_in_user(conn, user_fixture(%{email: noor.email}))
    }
  end

  defp tab(team, activity, query \\ ""),
    do: ~p"/teams/#{team}/activities/#{activity.id}/files" <> query

  defp page(team, file), do: ~p"/teams/#{team}/activities/#{file.activity_id}/files/#{file.id}"

  defp route(team, file, query \\ ""),
    do: ~p"/teams/#{team}/activities/#{file.activity_id}/files/#{file.id}/file" <> query

  defp overview(team, activity), do: ~p"/teams/#{team}/activities/#{activity.id}"

  # Added a minute apart, the first oldest.
  defp at(minutes), do: DateTime.add(~U[2026-12-02 03:00:00.000000Z], minutes, :minute)

  defp photo(ctx, minutes, attrs \\ %{}),
    do:
      record_file_fixture(
        ctx.activity,
        Map.merge(
          %{member_id: ctx.cam.id, inserted_at: at(minutes), name: "IMG_#{minutes}.jpeg"},
          attrs
        )
      )

  defp pdf(ctx, minutes, attrs \\ %{}),
    do:
      record_file_fixture(
        ctx.activity,
        Map.merge(
          %{
            bytes: pdf_fixture(),
            member_id: ctx.cam.id,
            inserted_at: at(minutes),
            name: "Doc #{minutes}.pdf"
          },
          attrs
        )
      )

  defp count(lv, selector),
    do: lv |> render() |> Floki.parse_fragment!() |> Floki.find(selector) |> length()

  defp ids(lv, selector),
    do:
      lv
      |> render()
      |> Floki.parse_fragment!()
      |> Floki.find(selector)
      |> Enum.map(&(&1 |> Floki.attribute("id") |> hd()))

  describe "the tab" do
    test "sits after Forms and before History, reads Files with no number, with or without files",
         ctx do
      {:ok, lv, _html} = live(ctx.admin, overview(ctx.team, ctx.activity))

      tabs =
        lv
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find("nav.tabs a")
        |> Enum.map(&Floki.text/1)

      tabs = Enum.map(tabs, &String.trim/1)
      assert Enum.take(tabs, -2) == ["Files", "History"]

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity))
      assert has_element?(lv, "#files-none", "No files yet")

      for n <- 1..14, do: photo(ctx, n)
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity))

      assert lv
             |> element("nav.tabs a", "Files")
             |> render()
             |> Floki.parse_fragment!()
             |> Floki.text()
             |> String.trim() == "Files"

      assert count(lv, "#files-grid > li") == 14
      refute has_element?(lv, "#files-kinds")
    end

    test "follows a file added or deleted elsewhere (#1183)", ctx do
      file = photo(ctx, 1)
      {:ok, lv, _html} = live(ctx.as_noor, tab(ctx.team, ctx.activity))
      assert count(lv, "#files-grid > li") == 1

      reloads(lv, fn ->
        photo(ctx, 2)
        Activity.changed(ctx.activity)
      end)

      assert count(lv, "#files-grid > li") == 2

      reloads(lv, fn -> :ok = DeleteFile.call(ctx.team, file, %{team_admin?: true}) end)
      assert count(lv, "#files-grid > li") == 1

      reloads(lv, fn ->
        {:ok, _file} = SetFileAccess.call(ctx.team, Repo.one!(RecordFile), true)
      end)

      assert has_element?(lv, "#files-none")
    end

    test "is missing on an activity with logged time, whose address is not found", ctx do
      chores = chore_activity_fixture(ctx.team, [60])
      {:ok, lv, _html} = live(ctx.admin, overview(ctx.team, chores))
      refute has_element?(lv, "nav.tabs a", "Files")
      assert_raise Web.Status.NotFound, fn -> live(ctx.admin, tab(ctx.team, chores)) end
    end

    test "Access filters by who may see a file", ctx do
      for n <- 1..10, do: photo(ctx, n, %{admins_only: n <= 2})
      for n <- 11..14, do: pdf(ctx, n)

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, "?access=members"))
      assert count(lv, "#files-grid > li") == 12

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, "?access=admins"))
      assert count(lv, "#files-grid > li") == 2

      # A member's tab reads as a team admin's Every member, and access changes nothing.
      {:ok, lv, _html} = live(ctx.as_noor, tab(ctx.team, ctx.activity, "?access=admins"))
      refute has_element?(lv, "#files-access")
      assert count(lv, "#files-grid > li") == 12
    end

    test "a choice that leaves none says so", ctx do
      photo(ctx, 1)
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, "?access=admins"))
      assert has_element?(lv, "#files-no-match", "Select All under Access to see every file.")
    end

    test "every choice rides in the address, and changing one keeps the others", ctx do
      photo(ctx, 1)
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, "?view=list"))

      lv |> form("#files-choices", %{files: %{access: "members"}}) |> render_change()
      assert_patch(lv, tab(ctx.team, ctx.activity, "?access=members&view=list"))

      lv |> element("#files-view-grid") |> render_click()
      assert_patch(lv, tab(ctx.team, ctx.activity, "?access=members"))

      lv |> form("#files-choices", %{files: %{sort: "name"}}) |> render_change()
      assert_patch(lv, tab(ctx.team, ctx.activity, "?sort=name&access=members"))
    end

    test "on an open tab, a choice reads the files again but not the rest of the page", ctx do
      kept = photo(ctx, 1)
      restricted = photo(ctx, 2)
      {:ok, lv, _html} = live(ctx.as_noor, tab(ctx.team, ctx.activity))
      assert count(lv, "#files-grid > li") == 2

      restricted |> Ecto.Changeset.change(admins_only: true) |> Repo.update!()
      ctx.activity |> Ecto.Changeset.change(title: "Renamed") |> Repo.update!()
      lv |> element("#files-view-list") |> render_click()

      assert ids(lv, "#files-list tr[id]") == ["files-list-#{kept.id}"]
      assert page_title(lv) =~ "Swiftwater training"
    end

    test "changing Access in Grid keeps a sort only List shows", ctx do
      photo(ctx, 1)
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, "?sort=by"))

      lv
      |> form("#files-choices")
      |> render_change(%{"_target" => ["files", "access"], "files" => %{"access" => "members"}})

      assert_patch(lv, tab(ctx.team, ctx.activity, "?sort=by&access=members"))
    end

    test "a value the tab doesn't know shows the start", ctx do
      photo(ctx, 1)

      {:ok, lv, _html} =
        live(ctx.admin, tab(ctx.team, ctx.activity, "?sort=y&access=z&view=w"))

      assert has_element?(lv, "#files-grid")
      assert has_element?(lv, "#files-sort option[selected][value=added-]")
      assert has_element?(lv, "#files-access option[selected][value='']")
    end

    test "Sort by orders the grid, and a sort only List offers shows newest under Newest", ctx do
      a = photo(ctx, 1, %{name: "b.jpeg"})
      b = photo(ctx, 2, %{name: "A.jpeg"})
      c = pdf(ctx, 3, %{name: "c.pdf"})
      order = fn query -> ids(lv_for(ctx, query), "#files-grid > li") end

      newest = Enum.map([c, b, a], &"files-grid-#{&1.id}")
      assert order.("") == newest
      assert order.("?sort=added") == Enum.reverse(newest)
      assert order.("?sort=name") == Enum.map([b, a, c], &"files-grid-#{&1.id}")
      assert order.("?sort=size-") |> hd() == "files-grid-#{c.id}"
      assert order.("?sort=by") == newest

      lv = lv_for(ctx, "?sort=by")
      assert has_element?(lv, "#files-sort option[selected][value=added-]")
      # List has no menu: its headers sort.
      lv = lv_for(ctx, "?view=list&sort=by")
      refute has_element?(lv, "#files-sort")
    end

    test "the grid shows every file with its name under it, and an undrawn PDF as a plain tile",
         ctx do
      p = photo(ctx, 1)
      d = pdf(ctx, 2, %{name: "Throw bag drill.pdf"})

      locked =
        record_file_fixture(ctx.activity, %{
          bytes: "%PDF-1.7 locked",
          name: "Locked.pdf",
          inserted_at: at(3)
        })

      {:ok, lv, _html} = live(ctx.as_noor, tab(ctx.team, ctx.activity))

      assert has_element?(
               lv,
               ~s|#files-grid-#{p.id} .file-grid-name[title="IMG_1.jpeg"]|,
               "IMG_1.jpeg"
             )

      assert has_element?(
               lv,
               ~s|#files-grid-#{p.id} a[href="#{page(ctx.team, p)}"] img[src*="size=tile"]|
             )

      assert has_element?(lv, "#files-grid-#{d.id} .file-grid-name", "Throw bag drill.pdf")
      assert has_element?(lv, "#files-grid-#{d.id} img[src*=\"size=tile\"]")
      assert has_element?(lv, "#files-grid-#{locked.id} .file-picture.is-plain", "PDF")
      assert has_element?(lv, "#files-grid-#{locked.id} .file-grid-name", "Locked.pdf")
    end

    test "the list has its columns, starts Added newest first, and every header sorts", ctx do
      a = photo(ctx, 1, %{name: "b.jpeg"})
      b = pdf(ctx, 2, %{name: "A.pdf", member_id: ctx.noor.id})
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, "?view=list"))

      headers =
        lv
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find("#activity-files-tab thead th > a")
        |> Enum.map(&(&1 |> Floki.text() |> String.replace(~r/[⇅↑↓]/u, "") |> String.trim()))

      assert headers == ["File", "Size", "Added by", "Added"]
      assert has_element?(lv, "#activity-files-tab th[aria-sort=descending]", "Added")
      assert ids(lv, "#files-list tr[id]") == ["files-list-#{b.id}", "files-list-#{a.id}"]
      assert has_element?(lv, "#files-list-#{a.id}", "Cameron Ruiz")
      assert has_element?(lv, "#files-list-#{a.id}", "Dec 1, 2026")
      assert has_element?(lv, ~s|#files-list-#{b.id}-name[href="#{page(ctx.team, b)}"]|, "A.pdf")

      for sort <- ~w(name size- by added) do
        assert has_element?(lv, ~s|#activity-files-tab thead a[href*="sort=#{sort}&view=list"]|),
               sort
      end

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, "?view=list&sort=by"))
      assert ids(lv, "#files-list tr[id]") == ["files-list-#{a.id}", "files-list-#{b.id}"]
    end

    defp lv_for(ctx, query) do
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, query))
      lv
    end
  end

  describe "Team admins only" do
    test "a member never gets one: tab, Overview, Previous and Next, page, and route",
         ctx do
      shown = photo(ctx, 1)
      hidden = photo(ctx, 2, %{admins_only: true})

      for conn <- [ctx.as_noor, ctx.as_cam] do
        {:ok, lv, _html} = live(conn, tab(ctx.team, ctx.activity))
        assert count(lv, "#files-grid > li") == 1
        refute has_element?(lv, "#files-grid-#{hidden.id}")

        {:ok, lv, _html} = live(conn, overview(ctx.team, ctx.activity))
        refute has_element?(lv, "#activity-files-#{hidden.id}")
        assert has_element?(lv, "#activity-files-all", "1 file")

        {:ok, lv, _html} = live(conn, page(ctx.team, shown))
        assert has_element?(lv, "#file-position", "1 of 1")

        assert_raise Ecto.NoResultsError, fn -> live(conn, page(ctx.team, hidden)) end
        assert_error_sent 404, fn -> get(conn, route(ctx.team, hidden)) end
      end

      # The member who added it gets nothing of it either; a team admin gets it all.
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity))
      assert count(lv, "#files-grid > li") == 2

      assert has_element?(
               lv,
               "#files-grid-#{hidden.id} .file-picture.is-locked .file-picture-lock"
             )

      {:ok, lv, _html} = live(ctx.admin, overview(ctx.team, ctx.activity))
      assert has_element?(lv, "#activity-files-#{hidden.id} .file-picture.is-locked")
      assert has_element?(lv, "#activity-files-all", "All 2 files")

      {:ok, lv, _html} = live(ctx.admin, page(ctx.team, hidden))
      assert has_element?(lv, "#file-admins-only-badge", "Team admins only")
      assert has_element?(lv, "#file-photo[src*=\"size=show\"]")
      assert has_element?(lv, "#file-bar-download[href*='download=1']", hidden.name)
      assert get(ctx.admin, route(ctx.team, hidden)).status == 200

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, "?view=list"))
      assert has_element?(lv, "#files-list-#{hidden.id} .badge", "Team admins only")
      assert has_element?(lv, "#files-list-#{hidden.id} .file-picture.is-locked")
    end

    test "only the grid's pictures spin until they load", ctx do
      file = photo(ctx, 1)

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity))
      assert has_element?(lv, "#files-grid-#{file.id}-picture.is-loading[phx-hook=PictureLoad]")

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, "?view=list"))
      assert has_element?(lv, "#files-list-#{file.id}-picture")
      refute has_element?(lv, "#files-list-#{file.id}-picture[phx-hook]")
      refute has_element?(lv, "#files-list-#{file.id}-picture .file-picture-busy")

      {:ok, lv, _html} = live(ctx.admin, overview(ctx.team, ctx.activity))
      refute has_element?(lv, "#activity-files-#{file.id} [phx-hook=PictureLoad]")
    end

    test "flipping the page's switch saves, says so, and the badge follows; a member has no switch",
         ctx do
      file = pdf(ctx, 1)
      {:ok, lv, _html} = live(ctx.admin, page(ctx.team, file))
      refute has_element?(lv, "#file-admins-only-badge")

      lv |> element("#file-admins-only") |> render_click()
      assert render(lv) =~ "Team admins only turned on."
      assert has_element?(lv, "#file-admins-only-badge")
      assert has_element?(lv, "#file-admins-only-hint", "Members don't see this file.")
      assert Repo.reload!(file).admins_only

      lv |> element("#file-admins-only") |> render_click()
      assert render(lv) =~ "Team admins only turned off."
      refute Repo.reload!(file).admins_only

      {:ok, lv, _html} = live(ctx.as_cam, page(ctx.team, file))
      refute has_element?(lv, "#file-admins-only")
      render_hook(lv, "access", %{})
      refute Repo.reload!(file).admins_only
    end
  end

  describe "a file's page" do
    test "has its title, breadcrumb, facts, and position, newest first whatever the tab showed",
         ctx do
      files = for n <- 1..14, do: pdf(ctx, n, %{name: "Doc #{n}.pdf"})
      second = Enum.at(files, 12)
      {:ok, lv, _html} = live(ctx.as_noor, page(ctx.team, second))

      assert page_title(lv) =~ "Doc 13.pdf"
      assert has_element?(lv, "h1", "Doc 13.pdf")
      assert has_element?(lv, ~s|.breadcrumbs a[href="#{tab(ctx.team, ctx.activity)}"]|, "Files")
      assert has_element?(lv, "#file-position", "2 of 14")

      assert has_element?(lv, "#file-on-label", "Activity")

      assert has_element?(
               lv,
               ~s|#file-on[href="#{overview(ctx.team, ctx.activity)}"]|,
               "01470: Swiftwater training"
             )

      assert has_element?(lv, "#file-added-by", "Cameron Ruiz")
      assert has_element?(lv, "#file-added", "Tue Dec 1, 2026, 20:13")
      assert has_element?(lv, "#file-size", "· 1 page")
      frame = "#file-frame-#{second.id}[phx-hook=PdfFrame][phx-update=ignore]"
      assert has_element?(lv, ~s|#{frame}[data-src*="size=original"]|)
      assert has_element?(lv, ~s|#{frame} .file-frame-loading img[src*="size=tile"]|)
      assert has_element?(lv, "#{frame} .file-frame-loading", "Loading the PDF…")
      refute has_element?(lv, "#{frame} iframe")
      assert has_element?(lv, "#file-first-page img")
      assert has_element?(lv, ~s|#file-next[href="#{page(ctx.team, Enum.at(files, 11))}"]|)
      assert has_element?(lv, ~s|#file-previous[href="#{page(ctx.team, List.last(files))}"]|)

      {:ok, lv, _html} = live(ctx.as_noor, page(ctx.team, List.last(files)))
      refute has_element?(lv, "#file-previous")
      assert has_element?(lv, "#file-steps span", "Previous")

      {:ok, lv, _html} = live(ctx.as_noor, page(ctx.team, hd(files)))
      refute has_element?(lv, "#file-next")
    end

    test "a locked PDF's page has the plain tile and Open for a phone", ctx do
      locked = record_file_fixture(ctx.activity, %{bytes: "%PDF-1.7 locked", name: "Locked.pdf"})
      {:ok, lv, _html} = live(ctx.as_noor, page(ctx.team, locked))
      assert has_element?(lv, "#file-first-page.is-plain", "PDF")
      assert has_element?(lv, ~s|#file-open[href*="size=original"]|, "Open")
    end

    test "Delete file: a team admin deletes any; a member their own while they see it", ctx do
      mine = photo(ctx, 1)
      theirs_file = photo(ctx, 2, %{member_id: ctx.noor.id})

      {:ok, lv, _html} = live(ctx.as_cam, page(ctx.team, theirs_file))
      refute has_element?(lv, "#file-delete")
      render_hook(lv, "delete", %{})
      assert Repo.get(RecordFile, theirs_file.id)

      {:ok, lv, _html} = live(ctx.as_cam, page(ctx.team, mine))

      assert has_element?(
               lv,
               "#file-delete[data-confirm='Delete IMG_1.jpeg? It is gone for good.']"
             )

      keys = for {_variant, key} <- RecordFile.keys(mine), do: key

      lv |> element("#file-delete") |> render_click()
      assert_redirect(lv, tab(ctx.team, ctx.activity))
      refute Repo.get(RecordFile, mine.id)
      for key <- keys, do: assert(FileStore.get(key) == {:error, :not_found})

      {:ok, lv, _html} = live(ctx.admin, page(ctx.team, theirs_file))
      lv |> element("#file-delete") |> render_click()
      flash = assert_redirect(lv, tab(ctx.team, ctx.activity))
      assert flash["info"] == "Deleted IMG_2.jpeg."
      refute Repo.get(RecordFile, theirs_file.id)
    end

    test "Rename file: whoever may delete it, with its ending and its address kept", ctx do
      file = pdf(ctx, 1, %{name: "scan0042.PDF"})
      {:ok, open, _html} = live(ctx.as_noor, page(ctx.team, file))
      refute has_element?(open, "#file-rename")
      render_hook(open, "ask-rename", %{})
      refute has_element?(open, "dialog[data-confirm-event=rename]")
      render_hook(open, "rename", %{"name" => "Forged"})
      assert Repo.reload!(file).name == "scan0042.PDF"

      {:ok, lv, _html} = live(ctx.as_cam, page(ctx.team, file))
      lv |> element("#file-rename", "Rename file") |> render_click()
      dialog = "dialog[data-confirm-event=rename]"
      assert has_element?(lv, "#{dialog} h2", "Rename this file")
      assert has_element?(lv, "#{dialog} #file-name[value=scan0042][required]")
      assert has_element?(lv, "#file-name-hint", "It keeps its ending, .PDF.")

      render_hook(lv, "rename", %{"name" => "  "})
      assert has_element?(lv, "#{dialog} #file-name-error", "Enter a name")
      assert has_element?(lv, "#{dialog} #file-name[value='']")
      render_hook(lv, "cancel-rename", %{})
      refute has_element?(lv, dialog)
      assert Repo.reload!(file).name == "scan0042.PDF"

      lv |> element("#file-rename") |> render_click()
      render_hook(lv, "rename", %{"name" => "Throw bag drills"})
      refute has_element?(lv, dialog)
      assert has_element?(lv, "#flash-info", "Renamed to Throw bag drills.PDF.")
      assert has_element?(lv, "h1", "Throw bag drills.PDF")
      assert page_title(lv) =~ "Throw bag drills.PDF"
      assert lv |> element("#file-delete") |> render() =~ "Delete Throw bag drills.PDF?"

      # Noor's page was open on it, and its address still works.
      render(open)
      assert has_element?(open, "h1", "Throw bag drills.PDF")
      {:ok, _lv, html} = live(ctx.as_noor, page(ctx.team, file))
      assert html =~ "Throw bag drills.PDF"

      conn = get(ctx.as_noor, route(ctx.team, file, "?download=1"))

      assert get_resp_header(conn, "content-disposition") == [
               ~s(attachment; filename="Throw bag drills.PDF")
             ]
    end

    test "an open page follows the file: one deleted or hidden elsewhere goes to the list",
         ctx do
      file = photo(ctx, 1)
      hidden = photo(ctx, 2)
      {:ok, lv, _html} = live(ctx.as_noor, page(ctx.team, file))
      {:ok, other, _html} = live(ctx.as_noor, page(ctx.team, hidden))

      {:ok, _file} = SetFileAccess.call(ctx.team, hidden, true)
      :ok = DeleteFile.call(ctx.team, file, %{team_admin?: true})

      flash = assert_redirect(lv, tab(ctx.team, ctx.activity))
      assert flash["info"] == "IMG_1.jpeg is no longer here."
      assert_redirect(other, tab(ctx.team, ctx.activity))
    end

    test "a member's own file set Team admins only since can't be deleted by them", ctx do
      mine = photo(ctx, 1)
      {:ok, lv, _html} = live(ctx.as_cam, page(ctx.team, mine))
      mine |> RecordFile.access_changeset(true) |> Repo.update!()
      render_hook(lv, "delete", %{})
      assert Repo.get(RecordFile, mine.id)
    end
  end

  describe "deleting many" do
    defp list(conn, ctx) do
      {:ok, lv, _html} = live(conn, tab(ctx.team, ctx.activity, "?view=list"))
      lv
    end

    defp check(lv, files),
      do:
        lv
        |> element("#files-list-form")
        |> render_change(%{"file_ids" => Enum.map(files, &to_string(&1.id))})

    defp confirm(lv), do: lv |> element("#files-list-form") |> render_submit()

    defp delete(lv),
      do:
        lv
        |> element("dialog[data-confirm-event=delete_checked]")
        |> render_hook("delete_checked")

    defp question(lv), do: text(lv, ".confirm-dialog-question")

    defp text(lv, selector),
      do: lv |> render() |> Floki.parse_fragment!() |> Floki.find(selector) |> Floki.text()

    test "a team admin checks files and deletes them with one button and one confirm", ctx do
      a = photo(ctx, 1)
      b = photo(ctx, 2, %{member_id: ctx.noor.id})
      c = pdf(ctx, 3)
      lv = list(ctx.admin, ctx)

      for file <- [a, b, c], do: assert(has_element?(lv, "#files-list-#{file.id}-check"))
      assert has_element?(lv, "#files-list-select-all")
      assert has_element?(lv, "#files-delete-checked[disabled]", "Delete files")
      assert has_element?(lv, "#files-bar-hint", "Check files, then delete them together.")

      check(lv, [a, b])
      refute has_element?(lv, "#files-bar-hint")
      assert has_element?(lv, "#files-delete-checked", "Delete 2 files")

      confirm(lv)
      assert question(lv) == "Delete IMG_2.jpeg and IMG_1.jpeg? They are gone for good."
      assert has_element?(lv, "dialog .btn-danger", "Delete 2 files")
      refute has_element?(lv, "dialog [data-part=check]:not([hidden])")

      delete(lv)

      assert has_element?(lv, "#flash-info", "Deleted 2 files.")
      refute Repo.get(RecordFile, a.id)
      refute Repo.get(RecordFile, b.id)
      assert Repo.get(RecordFile, c.id)
      assert ids(lv, "#files-list tr[id]") == ["files-list-#{c.id}"]
      assert has_element?(lv, "#files-delete-checked[disabled]", "Delete files")
    end

    test "past 3 the confirm counts, and from 10 it asks for the box ticked", ctx do
      files = for minutes <- 1..10, do: photo(ctx, minutes)
      lv = list(ctx.admin, ctx)

      check(lv, Enum.take(files, 4))
      confirm(lv)
      assert question(lv) == "Delete 4 files? They are gone for good."

      lv |> element("dialog[data-confirm-event=delete_checked]") |> render_hook("cancel_delete")
      refute has_element?(lv, "dialog[data-confirm-event=delete_checked]")

      check(lv, files)
      confirm(lv)

      assert text(lv, "dialog [data-part=check] span") ==
               "I understand 10 files are gone for good."
    end

    test "deletes the files the dialog named: not one checked since, and one gone counts", ctx do
      a = photo(ctx, 1)
      b = photo(ctx, 2)
      c = photo(ctx, 3)
      lv = list(ctx.admin, ctx)

      check(lv, [a, b])
      confirm(lv)
      check(lv, [a, b, c])
      :ok = DeleteFile.call(ctx.team, b, %{team_admin?: true})
      send(lv.pid, :files_added)
      delete(lv)

      assert has_element?(lv, "#flash-info", "Deleted 2 files.")
      refute Repo.get(RecordFile, a.id)
      assert Repo.get(RecordFile, c.id)
    end

    test "the confirm names only the checked files Access still shows", ctx do
      a = photo(ctx, 1, %{admins_only: true})
      b = photo(ctx, 2)
      c = photo(ctx, 3)
      lv = list(ctx.admin, ctx)

      check(lv, [a, b, c])
      lv |> form("#files-choices", %{files: %{access: "members"}}) |> render_change()
      assert has_element?(lv, "#files-delete-checked", "Delete 2 files")

      confirm(lv)
      assert question(lv) == "Delete IMG_3.jpeg and IMG_2.jpeg? They are gone for good."
      delete(lv)

      assert has_element?(lv, "#flash-info", "Deleted 2 files.")
      assert Repo.get(RecordFile, a.id)
    end

    test "Grid has no check boxes and no bar", ctx do
      photo(ctx, 1)
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity))
      refute has_element?(lv, "#files-grid input[type=checkbox]")
      refute has_element?(lv, "#files-bar")
    end

    test "a member checks only what they could delete, and the server refuses the rest", ctx do
      mine = photo(ctx, 1)
      locked = photo(ctx, 2, %{admins_only: true})
      theirs = photo(ctx, 3, %{member_id: ctx.noor.id})
      user = Repo.get_by!(App.Accounts.User, email: ctx.cam.email)
      checking = photo(ctx, 4, %{checking: true, added_by_user_id: user.id})
      lv = list(ctx.as_cam, ctx)

      assert has_element?(lv, "#files-list-#{checking.id}")

      assert has_element?(lv, "#files-list-#{mine.id}-check")
      refute has_element?(lv, "#files-list-#{theirs.id}-check")
      refute has_element?(lv, "#files-list-#{checking.id}-check")
      refute has_element?(lv, "#files-list-#{locked.id}")

      other = record_file_fixture(activity_fixture(ctx.team), %{member_id: ctx.cam.id})

      check(lv, [mine, theirs, locked, checking, other])
      confirm(lv)
      delete(lv)

      assert has_element?(lv, "#flash-error .toast-title", "Deleted 1 file.")
      assert has_element?(lv, "#flash-error", "You cannot delete IMG_4.jpeg and IMG_3.jpeg.")
      refute Repo.get(RecordFile, mine.id)
      for file <- [theirs, locked, checking, other], do: assert(Repo.get(RecordFile, file.id))
    end

    test "with nothing they could delete, a member gets no check boxes and no bar", ctx do
      photo(ctx, 1, %{member_id: ctx.noor.id})
      lv = list(ctx.as_cam, ctx)
      refute has_element?(lv, "#files-list input[type=checkbox]")
      refute has_element?(lv, "#files-bar")
    end

    test "a team admin viewing as a member deletes nothing", ctx do
      mine = photo(ctx, 1)
      conn = ctx.admin |> post(~p"/teams/#{ctx.team}/members/#{ctx.cam.id}/view-as") |> recycle()
      lv = list(conn, ctx)

      check(lv, [mine])
      confirm(lv)
      delete(lv)

      assert has_element?(lv, "#flash-error")
      assert Repo.get(RecordFile, mine.id)
    end
  end

  describe "the file route" do
    test "Download sends the kept bytes as an attachment, with nosniff and the sandbox", ctx do
      file = pdf(ctx, 1, %{name: "Near miss notes.pdf"})
      conn = get(ctx.as_noor, route(ctx.team, file, "?download=1"))

      assert conn.status == 200
      assert {:ok, conn.resp_body} == file |> RecordFile.key(:original) |> FileStore.get()

      assert get_resp_header(conn, "content-disposition") == [
               ~s(attachment; filename="Near miss notes.pdf")
             ]

      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
      assert get_resp_header(conn, "content-security-policy") == ["sandbox"]
      assert get_resp_header(conn, "content-type") == ["application/pdf"]

      # The page's frame gets it to show.
      conn = get(ctx.as_noor, route(ctx.team, file))

      assert [~s(inline; filename="Near miss notes.pdf")] =
               get_resp_header(conn, "content-disposition")
    end

    test "Download keeps quotes and accents in the name", ctx do
      file = pdf(ctx, 1, %{name: ~s(Café "final" notes.pdf)})
      conn = get(ctx.as_noor, route(ctx.team, file, "?download=1"))

      assert get_resp_header(conn, "content-disposition") == [
               ~s(attachment; filename="Café final notes.pdf"; filename*=UTF-8''Caf%C3%A9%20%22final%22%20notes.pdf)
             ]
    end

    test "a file every member sees is no-cache with an ETag, and 304 while they see it", ctx do
      file = photo(ctx, 1)
      conn = get(ctx.as_noor, route(ctx.team, file, "?size=tile"))
      assert get_resp_header(conn, "cache-control") == ["private, no-cache"]
      [etag] = get_resp_header(conn, "etag")

      conn =
        ctx.as_noor
        |> put_req_header("if-none-match", etag)
        |> get(route(ctx.team, file, "?size=tile"))

      assert conn.status == 304
      assert conn.resp_body == ""

      file |> RecordFile.access_changeset(true) |> Repo.update!()

      assert_error_sent 404, fn ->
        ctx.as_noor
        |> put_req_header("if-none-match", etag)
        |> get(route(ctx.team, file, "?size=tile"))
      end

      conn = get(ctx.admin, route(ctx.team, file, "?size=tile"))
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
      assert get_resp_header(conn, "etag") == []
    end

    test "a renamed file's ETag changes, so a copy kept under the old name goes", ctx do
      file = pdf(ctx, 1)
      conn = get(ctx.as_noor, route(ctx.team, file, "?download=1"))
      [etag] = get_resp_header(conn, "etag")
      file |> RecordFile.name_changeset("Throw bags.pdf") |> Repo.update!()

      conn =
        ctx.as_noor
        |> put_req_header("if-none-match", etag)
        |> get(route(ctx.team, file, "?download=1"))

      assert conn.status == 200
      refute get_resp_header(conn, "etag") == [etag]
    end

    test "another team's file id, or another activity's, is not found on every files route",
         ctx do
      file = photo(ctx, 1)
      other_activity = activity_fixture(ctx.team)
      moved = %{file | activity_id: other_activity.id}

      assert_raise Ecto.NoResultsError, fn -> live(ctx.admin, page(ctx.team, moved)) end
      assert_error_sent 404, fn -> get(ctx.admin, route(ctx.team, moved)) end

      other = team_fixture(%{files_enabled: true})
      theirs = record_file_fixture(activity_fixture(other))
      wrong = %{theirs | activity_id: ctx.activity.id}
      assert_raise Ecto.NoResultsError, fn -> live(ctx.admin, page(ctx.team, wrong)) end
      assert_error_sent 404, fn -> get(ctx.admin, route(ctx.team, wrong)) end
    end
  end

  describe "a deleted activity" do
    test "a member gets none of it; a team admin opens the tab, a page, and the file", ctx do
      file = photo(ctx, 1)

      ctx.activity
      |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(:second))
      |> Repo.update!()

      assert_raise Web.Status.NotFound, fn -> live(ctx.as_cam, tab(ctx.team, ctx.activity)) end
      assert_raise Ecto.NoResultsError, fn -> live(ctx.as_cam, page(ctx.team, file)) end
      assert_error_sent 404, fn -> get(ctx.as_cam, route(ctx.team, file)) end

      assert {:ok, _lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity))
      assert {:ok, _lv, _html} = live(ctx.admin, page(ctx.team, file))
      assert get(ctx.admin, route(ctx.team, file)).status == 200
    end
  end

  describe "Overview" do
    test "shows the newest 8 of 10 photos and counts every file", ctx do
      photos = for n <- 1..10, do: photo(ctx, n)
      for n <- 11..14, do: pdf(ctx, n)
      {:ok, lv, _html} = live(ctx.as_noor, overview(ctx.team, ctx.activity))

      assert count(lv, "#activity-files .file-strip > li") == 8
      assert has_element?(lv, "#activity-files-#{List.last(photos).id}")
      refute has_element?(lv, "#activity-files-#{hd(photos).id}")

      assert has_element?(
               lv,
               ~s|#activity-files-all[href="#{tab(ctx.team, ctx.activity)}"]|,
               "All 14 files"
             )
    end

    test "says 1 file for one, and shows nothing with none", ctx do
      {:ok, lv, _html} = live(ctx.as_noor, overview(ctx.team, ctx.activity))
      refute has_element?(lv, "#activity-files")

      pdf(ctx, 1)
      {:ok, lv, _html} = live(ctx.as_noor, overview(ctx.team, ctx.activity))
      assert has_element?(lv, "#activity-files-all", "1 file")
      refute has_element?(lv, "#activity-files .file-strip")
    end
  end

  describe "Files off" do
    test "hides the tab and Overview's photos, and every address is not found", ctx do
      file = photo(ctx, 1)
      team = ctx.team |> Ecto.Changeset.change(files_enabled: false) |> Repo.update!()

      {:ok, lv, _html} = live(ctx.admin, overview(team, ctx.activity))
      refute has_element?(lv, "nav.tabs a", "Files")
      refute has_element?(lv, "#activity-files")

      assert_raise Web.Status.NotFound, fn -> live(ctx.admin, tab(team, ctx.activity)) end
      assert_raise Web.Status.NotFound, fn -> live(ctx.admin, page(team, file)) end
      assert_error_sent 404, fn -> get(ctx.admin, route(team, file)) end

      # The rows and stored files are still there, and show again once it's on.
      assert Repo.get(RecordFile, file.id)
      assert file |> record_file_bytes() |> Enum.all?(&match?({:ok, _bytes}, &1))
      team |> Ecto.Changeset.change(files_enabled: true) |> Repo.update!()
      {:ok, lv, _html} = live(ctx.admin, overview(team, ctx.activity))
      assert has_element?(lv, "#activity-files-#{file.id}")
    end
  end

  describe "Add files" do
    test "is green over the files, for a team admin and any member, and not in Actions", ctx do
      # Cam attended; Noor didn't, and adds all the same.
      for conn <- [ctx.admin, ctx.as_cam, ctx.as_noor] do
        {:ok, lv, html} = live(conn, tab(ctx.team, ctx.activity))
        assert has_element?(lv, "#files-actions #files-add.btn-success", "Add files")
        refute has_element?(lv, "#files-add[href]")
        assert Web.MainButtons.problems(html) == []
        refute has_element?(lv, "#activity-actions a", "Add files")

        # The whole tab takes a drop, and the hint says so where a drop works.
        assert has_element?(
                 lv,
                 "#activity-files-tab[phx-hook=FileDrop][data-upload=files][data-many]"
               )

        assert has_element?(lv, "#files-hint .drop-words", "Or drop them anywhere on this page.")
        assert has_element?(lv, "#files-hint", "Up to 20 at a time, 25 MB each.")
        assert has_element?(lv, "#files-none .drop-words", "Drop photos and documents here")
        assert has_element?(lv, "#files-add-form input[type=file][name=files][multiple]")
        refute has_element?(lv, "#files-add-form input[capture]")
      end
    end

    test "a team admin has Only team admins see the files I add, and its hint says so", ctx do
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity))
      assert has_element?(lv, "#files-actions #files-admins-only[type=checkbox]")

      assert has_element?(
               lv,
               ~s|label[for="files-admins-only"]|,
               "Only team admins see the files I add"
             )

      assert has_element?(
               lv,
               "#files-hint",
               "Nothing that shows or names someone the team came to help, unless only team admins see it."
             )

      {:ok, lv, _html} = live(ctx.as_cam, tab(ctx.team, ctx.activity))
      refute has_element?(lv, "#files-admins-only")

      assert has_element?(
               lv,
               "#files-hint",
               "Nothing that shows or names someone the team came to help."
             )

      refute has_element?(lv, "#files-hint", "unless")
    end

    test "nobody adds to an activity D4H deleted, a team admin either", ctx do
      ctx.activity
      |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(:second))
      |> Repo.update!()

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity))
      refute has_element?(lv, "#files-add")
    end

    test "is green for a member whose panel shows only published travel, which has no buttons",
         ctx do
      ctx.team |> Ecto.Changeset.change(travel_enabled: true) |> Repo.update!()
      started_at = DateTime.utc_now() |> DateTime.add(-3, :day) |> DateTime.truncate(:second)

      activity =
        ctx.activity
        |> Ecto.Changeset.change(
          activity_kind: "incident",
          started_at: started_at,
          finished_at: DateTime.add(started_at, 5, :hour),
          is_published: true
        )
        |> Repo.update!()

      Repo.insert!(%Trip{
        team_id: ctx.team.id,
        activity_id: activity.id,
        member_id: ctx.cam.id,
        d4h_attendance_id: Repo.get_by!(Attendance, member_id: ctx.cam.id).d4h_attendance_id,
        travel: "icp",
        km: 25
      })

      {:ok, lv, html} = live(ctx.as_cam, tab(ctx.team, activity))
      assert has_element?(lv, "#activity-your-travel")
      assert has_element?(lv, "#files-actions #files-add.btn-success", "Add files")
      assert Web.MainButtons.problems(html) == []
    end
  end

  describe "adding" do
    defp pick(lv, files) do
      file_input(
        lv,
        "#files-add-form",
        :files,
        for(
          {name, bytes, type} <- files,
          do: %{name: name, content: bytes, type: type, size: byte_size(bytes)}
        )
      )
    end

    defp upload(lv, files) do
      input = pick(lv, files)
      for {name, _bytes, _type} <- files, do: render_upload(input, name)
      settle(lv)
    end

    # Each file goes in under App.TaskSupervisor, and the page hears once it's in.
    defp settle(lv) do
      for pid <- Task.Supervisor.children(App.TaskSupervisor) do
        ref = Process.monitor(pid)
        assert_receive {:DOWN, ^ref, :process, ^pid, _reason}, 5000
      end

      render(lv)
      lv
    end

    # The browser sends the form's change as files are picked.
    defp picked(lv), do: lv |> form("#files-add-form") |> render_change(%{"_target" => ["files"]})

    test "a member's photo and PDF show on the tab at once, for every member", ctx do
      # Noor didn't attend, and adds all the same.
      {:ok, lv, _html} = live(ctx.as_noor, tab(ctx.team, ctx.activity))
      # Forged: a member's files are for every member.
      lv |> element("#files-add-form") |> render_change(%{"admins_only" => "true"})

      upload(lv, [
        {"IMG_0412.jpeg", located_jpeg_fixture(80, 60), "image/jpeg"},
        {"Throw bags.pdf", pdf_fixture(2), "application/pdf"}
      ])

      files = Repo.all(RecordFile)
      assert files |> Enum.map(& &1.name) |> Enum.sort() == ["IMG_0412.jpeg", "Throw bags.pdf"]
      assert Enum.all?(files, &(&1.member_id == ctx.noor.id and not &1.admins_only))
      assert Enum.find(files, &(&1.kind == :document)).pages == 2

      for file <- files, do: assert(has_element?(lv, "#files-grid-#{file.id}", file.name))
      refute has_element?(lv, ".is-uploading")
      refute has_element?(lv, "#files-none")
      refute has_element?(lv, "#flash-error")
    end

    test "each file shows as it uploads, with how far it has got and Cancel", ctx do
      {:ok, lv, _html} = live(ctx.as_cam, tab(ctx.team, ctx.activity))
      input = pick(lv, [{"Throw bags.pdf", pdf_fixture(2), "application/pdf"}])
      render_upload(input, "Throw bags.pdf", 62)

      assert has_element?(lv, "#files-grid .is-uploading", "62%")
      assert has_element?(lv, "#files-grid .is-uploading .file-grid-name", "Throw bags.pdf")
      refute has_element?(lv, "#files-none")

      lv |> element("#files-grid .is-uploading a", "Cancel") |> render_click()
      refute has_element?(lv, ".is-uploading")
      assert Repo.all(RecordFile) == []
    end

    test "in the list, the count sits over the table, under the uploads", ctx do
      for n <- 1..6, do: pdf(ctx, n)
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, "?view=list"))
      input = pick(lv, [{"Throw bags.pdf", pdf_fixture(2), "application/pdf"}])
      render_upload(input, "Throw bags.pdf", 62)

      assert has_element?(lv, "#files-count", "6 files")
      assert has_element?(lv, "#files-uploading + #files-count")
    end

    test "a team admin's check box sets Team admins only on each", ctx do
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity))
      lv |> form("#files-add-form", %{"admins_only" => "true"}) |> render_change()
      upload(lv, [{"Subject.png", png_fixture(40, 30), "image/png"}])

      assert [%RecordFile{admins_only: true}] = Repo.all(RecordFile)
    end

    test "a file keeps the check box as it was when it was picked", ctx do
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity))
      lv |> form("#files-add-form", %{"admins_only" => "true"}) |> render_change()
      input = pick(lv, [{"Subject.png", png_fixture(40, 30), "image/png"}])
      render_upload(input, "Subject.png", 50)
      picked(lv)

      lv |> form("#files-add-form", %{"admins_only" => "false"}) |> render_change()
      render_upload(input, "Subject.png", 50)
      settle(lv)

      assert [%RecordFile{admins_only: true}] = Repo.all(RecordFile)
    end

    test "any type is taken, a photo it can't read is refused by name, the rest go on", ctx do
      {:ok, lv, _html} = live(ctx.as_cam, tab(ctx.team, ctx.activity))

      upload(lv, [
        {"Roster.xlsx", "PK\x03\x04 not a photo", "application/vnd.ms-excel"},
        {"Notes.pdf", "Just some words, not a PDF.", "application/pdf"},
        {"Broken.png", <<0x89, "PNG", "not really">>, "image/png"},
        {"Map.png", png_fixture(40, 30), "image/png"}
      ])

      assert has_element?(lv, "#flash-error", "Broken.png: SAR Duty cannot read this photo.")
      refute render(lv) =~ "Roster.xlsx:"

      assert RecordFile |> Repo.all() |> Enum.map(& &1.name) |> Enum.sort() ==
               ["Map.jpeg", "Notes.pdf", "Roster.xlsx"]
    end

    test "a file over 25 MB is refused by name, and the rest still add", ctx do
      {:ok, lv, _html} = live(ctx.as_cam, tab(ctx.team, ctx.activity))
      big = :binary.copy("a", 25_000_001)

      input =
        file_input(lv, "#files-add-form", :files, [
          %{name: "Huge.pdf", content: big, type: "application/pdf", size: byte_size(big)},
          %{name: "Map.png", content: png_fixture(40, 30), type: "image/png"}
        ])

      assert {:error, [[_ref, :too_large]]} = render_upload(input, "Huge.pdf")
      picked(lv)
      assert has_element?(lv, "#flash-error", "Huge.pdf: Select files under 25 MB each.")
      refute has_element?(lv, ".is-uploading", "Huge.pdf")

      render_upload(input, "Map.png")
      settle(lv)
      assert [%RecordFile{name: "Map.jpeg"}] = Repo.all(RecordFile)
    end

    test "past 20 at once, the rest are left out", ctx do
      {:ok, lv, _html} = live(ctx.as_cam, tab(ctx.team, ctx.activity))
      bytes = png_fixture(4, 4)

      input =
        file_input(
          lv,
          "#files-add-form",
          :files,
          for(n <- 1..21, do: %{name: "#{n}.png", content: bytes, type: "image/png"})
        )

      render_upload(input, "1.png")
      picked(lv)
      assert has_element?(lv, "#flash-error", "Add up to 20 files at a time.")
      assert has_element?(lv, "#flash-error", "The rest were left out.")
      settle(lv)
      assert count(lv, "#files-grid > li") == 20
    end

    test "leaving the page while it adds still adds every file and clears the upload", ctx do
      {:ok, lv, _html} = live(ctx.as_cam, tab(ctx.team, ctx.activity))
      staging = Path.join(System.tmp_dir!(), "sarduty-add-files-*")
      staged = Path.wildcard(staging)

      input =
        pick(lv, [
          {"Throw bags.pdf", pdf_fixture(2), "application/pdf"},
          {"Map.png", png_fixture(40, 30), "image/png"}
        ])

      Process.flag(:trap_exit, true)
      render_upload(input, "Throw bags.pdf")
      render_upload(input, "Map.png")
      tasks = Task.Supervisor.children(App.TaskSupervisor)
      Process.exit(lv.pid, :kill)

      for task <- tasks do
        ref = Process.monitor(task)
        assert_receive {:DOWN, ^ref, :process, ^task, _reason}, 5000
      end

      assert RecordFile |> Repo.all() |> Enum.map(& &1.name) |> Enum.sort() ==
               ["Map.jpeg", "Throw bags.pdf"]

      assert Path.wildcard(staging) == staged
    end

    test "a team admin viewing as a member adds nothing", ctx do
      conn = ctx.admin |> post(~p"/teams/#{ctx.team}/members/#{ctx.cam.id}/view-as") |> recycle()
      {:ok, lv, _html} = live(conn, tab(ctx.team, ctx.activity))

      input = pick(lv, [{"Map.png", png_fixture(40, 30), "image/png"}])
      render_upload(input, "Map.png")
      settle(lv)

      assert has_element?(lv, "#flash-error")
      assert Repo.all(RecordFile) == []
    end
  end

  describe "every type (Part 2)" do
    defp sheet(ctx, minutes),
      do:
        record_file_fixture(ctx.activity, %{
          bytes: "PK\x03\x04 a spreadsheet",
          name: "Sign-in sheet.xlsx",
          member_id: ctx.cam.id,
          inserted_at: at(minutes)
        })

    test "an .xlsx shows as the plain tile XLSX, and its page only downloads", ctx do
      file = sheet(ctx, 1)
      {:ok, lv, _html} = live(ctx.as_noor, tab(ctx.team, ctx.activity))
      assert has_element?(lv, "#files-grid-#{file.id}-picture .file-picture-type", "XLSX")
      assert has_element?(lv, "#files-grid-#{file.id}", "Sign-in sheet.xlsx")

      {:ok, lv, _html} = live(ctx.as_noor, tab(ctx.team, ctx.activity, "?view=list"))
      assert has_element?(lv, "#files-list-#{file.id}-picture", "XLSX")

      {:ok, lv, _html} = live(ctx.as_noor, page(ctx.team, file))
      assert has_element?(lv, "#file-plain-download[href*='download=1']", "XLSX")
      assert has_element?(lv, "#file-plain-download", "Sign-in sheet.xlsx")
      refute has_element?(lv, "#file-bar-download")
      refute has_element?(lv, ".file-view-frame")
      refute has_element?(lv, "#file-photo")
      assert has_element?(lv, "#file-download")

      # Never sent to show in the page, even without ?download=1.
      conn = get(ctx.as_noor, route(ctx.team, file))
      assert conn.resp_body == "PK\x03\x04 a spreadsheet"

      assert get_resp_header(conn, "content-disposition") == [
               ~s(attachment; filename="Sign-in sheet.xlsx")
             ]
    end
  end
end
