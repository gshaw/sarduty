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

  # cspell:ignore Noor -- Noor Aziz, of the Coast Range SAR cast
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

      assert has_element?(lv, "#files-kind-all", "14")
    end

    test "follows a file added or deleted elsewhere (#1183)", ctx do
      file = photo(ctx, 1)
      {:ok, lv, _html} = live(ctx.as_noor, tab(ctx.team, ctx.activity))
      assert has_element?(lv, "#files-kind-all", "1")

      reloads(lv, fn ->
        photo(ctx, 2)
        Activity.changed(ctx.activity)
      end)

      assert has_element?(lv, "#files-kind-all", "2")

      reloads(lv, fn -> :ok = DeleteFile.call(ctx.team, file, %{team_admin?: true}) end)
      assert has_element?(lv, "#files-kind-all", "1")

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

    test "on a phone, Actions show under the files", ctx do
      {:ok, lv, _html} = live(ctx.as_cam, tab(ctx.team, ctx.activity))
      assert has_element?(lv, ".activity-columns.is-files #activity-actions #activity-add-files")
    end

    test "counts photos and documents, and Photos and Documents filter", ctx do
      for n <- 1..10, do: photo(ctx, n)
      for n <- 11..14, do: pdf(ctx, n)
      {:ok, lv, _html} = live(ctx.as_noor, tab(ctx.team, ctx.activity))

      assert has_element?(lv, "#files-kind-all[aria-current=page]", "14")
      assert has_element?(lv, "#files-kind-photos", "10")
      assert has_element?(lv, "#files-kind-documents", "4")
      assert count(lv, "#files-grid > li") == 14

      {:ok, lv, _html} = live(ctx.as_noor, tab(ctx.team, ctx.activity, "?kind=documents"))
      assert count(lv, "#files-grid > li") == 4
      assert has_element?(lv, "#files-kind-documents[aria-current=page]")

      {:ok, lv, _html} = live(ctx.as_noor, tab(ctx.team, ctx.activity, "?kind=photos"))
      assert count(lv, "#files-grid > li") == 10
    end

    test "Access filters by who may see a file, and the counts follow it", ctx do
      for n <- 1..10, do: photo(ctx, n, %{admins_only: n <= 2})
      for n <- 11..14, do: pdf(ctx, n)

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, "?access=members"))
      assert has_element?(lv, "#files-kind-all", "12")
      assert has_element?(lv, "#files-kind-photos", "8")

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, "?access=admins"))
      assert has_element?(lv, "#files-kind-all", "2")
      assert count(lv, "#files-grid > li") == 2

      # A member's tab reads as a team admin's Every member, and access changes nothing.
      {:ok, lv, _html} = live(ctx.as_noor, tab(ctx.team, ctx.activity, "?access=admins"))
      assert has_element?(lv, "#files-kind-all", "12")
      refute has_element?(lv, "#files-access")
      assert count(lv, "#files-grid > li") == 12
    end

    test "a choice that leaves none says so", ctx do
      photo(ctx, 1)
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, "?kind=documents"))
      assert has_element?(lv, "#files-no-match", "Select All to see every file.")

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, "?access=admins"))
      assert has_element?(lv, "#files-no-match", "Select All under Access to see every file.")
    end

    test "every choice rides in the address, and changing one keeps the others", ctx do
      photo(ctx, 1)
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, "?kind=photos&view=list"))

      lv |> form("#files-choices", %{files: %{access: "members"}}) |> render_change()
      assert_patch(lv, tab(ctx.team, ctx.activity, "?kind=photos&access=members&view=list"))

      lv |> element("#files-view-grid") |> render_click()
      assert_patch(lv, tab(ctx.team, ctx.activity, "?kind=photos&access=members"))

      lv |> form("#files-choices", %{files: %{sort: "name"}}) |> render_change()
      assert_patch(lv, tab(ctx.team, ctx.activity, "?kind=photos&sort=name&access=members"))

      lv |> element("#files-kind-all") |> render_click()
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
      assert has_element?(lv, "#files-kind-all", "1")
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
        live(ctx.admin, tab(ctx.team, ctx.activity, "?kind=x&sort=y&access=z&view=w"))

      assert has_element?(lv, "#files-kind-all[aria-current=page]")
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

    test "the grid shows a photo with no name, a PDF with its name, and an undrawn PDF as a plain tile",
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

      refute has_element?(lv, "#files-grid-#{p.id} .file-grid-name")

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
    test "a member never gets one: tab, counts, Overview, Previous and Next, page, and route",
         ctx do
      shown = photo(ctx, 1)
      hidden = photo(ctx, 2, %{admins_only: true})

      for conn <- [ctx.as_noor, ctx.as_cam] do
        {:ok, lv, _html} = live(conn, tab(ctx.team, ctx.activity))
        assert has_element?(lv, "#files-kind-all", "1")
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
      assert has_element?(lv, "#files-kind-all", "2")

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

      assert has_element?(
               lv,
               ~s|#file-on[href="#{overview(ctx.team, ctx.activity)}"]|,
               "01470: Swiftwater training"
             )

      assert has_element?(lv, "#file-added-by", "Cameron Ruiz")
      assert has_element?(lv, "#file-added", "Tue Dec 1, 2026, 20:13")
      assert has_element?(lv, "#file-size", "· 1 page")
      assert has_element?(lv, ~s|#file-frame[src*="size=original"]|)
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

    test "a member's own file set Team admins only since can't be deleted by them", ctx do
      mine = photo(ctx, 1)
      {:ok, lv, _html} = live(ctx.as_cam, page(ctx.team, mine))
      mine |> RecordFile.access_changeset(true) |> Repo.update!()
      render_hook(lv, "delete", %{})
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
    test "hides the tab, Add files, and Overview's photos, and every address is not found", ctx do
      file = photo(ctx, 1)
      team = ctx.team |> Ecto.Changeset.change(files_enabled: false) |> Repo.update!()

      {:ok, lv, _html} = live(ctx.admin, overview(team, ctx.activity))
      refute has_element?(lv, "nav.tabs a", "Files")
      refute has_element?(lv, "#activity-add-files")
      refute has_element?(lv, "#activity-files")

      assert_raise Web.Status.NotFound, fn -> live(ctx.admin, tab(team, ctx.activity)) end
      assert_raise Web.Status.NotFound, fn -> live(ctx.admin, page(team, file)) end

      assert_raise Web.Status.NotFound, fn ->
        live(ctx.admin, ~p"/teams/#{team}/activities/#{ctx.activity.id}/files/new")
      end

      assert_error_sent 404, fn -> get(ctx.admin, route(team, file)) end

      # The rows and stored files are still there, and show again once it's on.
      assert Repo.get(RecordFile, file.id)
      assert file |> record_file_bytes() |> Enum.all?(&match?({:ok, _bytes}, &1))
      team |> Ecto.Changeset.change(files_enabled: true) |> Repo.update!()
      {:ok, lv, _html} = live(ctx.admin, overview(team, ctx.activity))
      assert has_element?(lv, "#activity-files-#{file.id}")
    end
  end

  describe "Add files in Actions" do
    test "for a team admin and a member who attended, and nobody else",
         ctx do
      add = ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}/files/new"

      for conn <- [ctx.admin, ctx.as_cam] do
        {:ok, lv, _html} = live(conn, overview(ctx.team, ctx.activity))

        assert has_element?(
                 lv,
                 ~s|#activity-actions #activity-add-files[href="#{add}"]|,
                 "Add files"
               )
      end

      {:ok, lv, _html} = live(ctx.as_noor, overview(ctx.team, ctx.activity))
      refute has_element?(lv, "#activity-add-files")
    end

    test "the tab has it too, over the files from the first, for whoever may add", ctx do
      add = ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}/files/new"

      {:ok, lv, html} = live(ctx.admin, tab(ctx.team, ctx.activity))
      assert has_element?(lv, ~s|#files-actions #files-add[href="#{add}"]|, "Add files")
      assert has_element?(lv, "#files-add.btn-secondary")
      assert Web.MainButtons.problems(html) == []
      refute has_element?(lv, "#files-none-add")

      photo(ctx, 1)

      for conn <- [ctx.admin, ctx.as_cam] do
        {:ok, lv, _html} = live(conn, tab(ctx.team, ctx.activity))
        assert has_element?(lv, ~s|#activity-files-tab #files-add[href="#{add}"]|, "Add files")
      end

      {:ok, lv, _html} = live(ctx.as_noor, tab(ctx.team, ctx.activity))
      refute has_element?(lv, "#files-add")
    end

    test "is blue for a member whose panel shows only published travel, which has no buttons",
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
      assert has_element?(lv, "#files-actions #files-add.btn-primary", "Add files")
      assert Web.MainButtons.problems(html) == []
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
      refute has_element?(lv, "#file-frame")
      refute has_element?(lv, "#file-photo")
      assert has_element?(lv, "#file-download")

      # Never sent to show in the page, even without ?download=1.
      conn = get(ctx.as_noor, route(ctx.team, file))
      assert conn.resp_body == "PK\x03\x04 a spreadsheet"

      assert get_resp_header(conn, "content-disposition") == [
               ~s(attachment; filename="Sign-in sheet.xlsx")
             ]
    end

    test "an .xlsx counts under Documents and a .zip under Other, which shows only then",
         ctx do
      photo(ctx, 1)
      sheet(ctx, 2)
      {:ok, lv, _html} = live(ctx.as_noor, tab(ctx.team, ctx.activity))
      assert has_element?(lv, "#files-kind-documents", "1")
      refute has_element?(lv, "#files-kind-other")

      record_file_fixture(ctx.activity, %{
        bytes: "PK\x03\x04 a zip",
        name: "Track.zip",
        admins_only: true,
        inserted_at: at(3)
      })

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity))
      assert has_element?(lv, "#files-kind-other", "1")

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, "?kind=other"))
      assert count(lv, "#files-grid > li") == 1

      # Access leaves none of them: Other stays, at 0.
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.activity, "?access=members"))
      assert has_element?(lv, "#files-kind-other", "0")
    end
  end
end
