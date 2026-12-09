defmodule Web.ActivityLive.PhotosTest do
  use Web.ConnCase

  import App.AccountsFixtures
  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.ActivityPhoto
  alias App.Operation.AcceptActivityPhotos
  alias App.Operation.DeleteActivityPhoto
  alias App.Repo

  # cspell:ignore Noor -- Noor Aziz, of the Coast Range SAR cast
  # An activity's photos on its Overview (#1032): under the map, with a viewer over the
  # page. No Photos page and no tab.
  setup %{conn: conn} do
    team = member_logins_team_fixture(%{name: "Coast Range SAR", activity_photos_enabled: true})
    admin = user_fixture()
    manager_fixture(team, %{email: admin.email, name: "Alex Chen"})
    cam = member_fixture(team, %{name: "Cameron Ruiz", d4h_permission: 2})
    noor = member_fixture(team, %{name: "Noor Aziz", d4h_permission: 2})
    activity = activity_fixture(team, %{title: "Swiftwater training"})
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

  defp overview(team, activity), do: ~p"/teams/#{team}/activities/#{activity.id}"
  defp view(team, photo), do: ~p"/teams/#{team}/activities/#{photo.activity_id}?photo=#{photo.id}"

  defp accepted(ctx, count),
    do:
      for(
        _n <- 1..count,
        do: activity_photo_fixture(ctx.activity, %{status: :accepted, member_id: ctx.cam.id})
      )

  defp waiting(ctx, count, member \\ nil),
    do:
      for(
        _n <- 1..count,
        do: activity_photo_fixture(ctx.activity, %{member_id: (member || ctx.cam).id})
      )

  defp count(lv, selector),
    do: lv |> render() |> Floki.parse_fragment!() |> Floki.find(selector) |> length()

  describe "the photos, under the map" do
    test "with no photos, whoever may add has Add photos among the actions", ctx do
      {:ok, lv, _html} = live(ctx.admin, overview(ctx.team, ctx.activity))

      assert has_element?(lv, "#activity-map")
      refute has_element?(lv, "#activity-photos")
      refute has_element?(lv, "#activity-photos-all")

      add = ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}/photos/new"

      assert has_element?(
               lv,
               ~s|#activity-actions #activity-photos-add[href="#{add}"]|,
               "Add photos"
             )

      # A member who attended adds; one who did not has nothing about photos.
      {:ok, lv, _html} = live(ctx.as_cam, overview(ctx.team, ctx.activity))
      assert has_element?(lv, "#activity-actions #activity-photos-add")

      {:ok, lv, _html} = live(ctx.as_noor, overview(ctx.team, ctx.activity))
      refute has_element?(lv, "#activity-photos-add")
    end

    test "the map stays, with the photos under it as thumbs that open the viewer", ctx do
      [photo] = accepted(ctx, 1)
      {:ok, lv, _html} = live(ctx.as_noor, overview(ctx.team, ctx.activity))

      assert has_element?(lv, ".activity-columns-main #activity-map")
      assert count(lv, "#activity-map") == 1
      assert count(lv, "#activity-photos > li") == 1
      assert has_element?(lv, ~s|#activity-photo-#{photo.id} a[href="#{view(ctx.team, photo)}"]|)
      assert has_element?(lv, ~s|#activity-photo-#{photo.id} img[alt="Photo from Cameron Ruiz"]|)
      assert has_element?(lv, ~s|#activity-photo-#{photo.id} img[src*="size=tile"]|)
      # Any thumb opens the viewer, so the link shows only when some are not shown.
      refute has_element?(lv, "#activity-photos-all")
    end

    test "never more than 8 thumbs, and then a link counts them all", ctx do
      photos = accepted(ctx, 9)
      {:ok, lv, _html} = live(ctx.as_noor, overview(ctx.team, ctx.activity))

      assert count(lv, "#activity-photos > li") == 8
      assert has_element?(lv, "#activity-photo-#{Enum.at(photos, 7).id}")
      refute has_element?(lv, "#activity-photo-#{List.last(photos).id}")

      # All 9 photos opens the viewer at the first.
      assert has_element?(
               lv,
               ~s|#activity-photos-all[href="#{view(ctx.team, hd(photos))}"]|,
               "All 9 photos"
             )
    end

    test "no Photos tab, and its old address is not found", ctx do
      accepted(ctx, 1)
      {:ok, lv, _html} = live(ctx.admin, overview(ctx.team, ctx.activity))
      refute has_element?(lv, "nav.tabs a", "Photos")

      photos = ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}" <> "/photos"
      assert get(ctx.admin, photos).status == 404
    end

    test "an incident shows its photos and takes more", ctx do
      [photo] = accepted(ctx, 1)
      ctx.activity |> Ecto.Changeset.change(activity_kind: "incident") |> Repo.update!()

      {:ok, lv, _html} = live(ctx.admin, overview(ctx.team, ctx.activity))
      assert has_element?(lv, "#activity-photo-#{photo.id}")
      assert has_element?(lv, "#activity-photos-add")

      {:ok, lv, _html} = live(ctx.admin, view(ctx.team, photo))
      assert has_element?(lv, "#photo-viewer")
    end

    test "with Activity photos off, the Overview is as it was", ctx do
      accepted(ctx, 2)
      waiting(ctx, 1)
      ctx.team |> Ecto.Changeset.change(activity_photos_enabled: false) |> Repo.update!()

      {:ok, lv, _html} = live(ctx.admin, overview(ctx.team, ctx.activity))
      assert has_element?(lv, "#activity-map")
      refute has_element?(lv, "#activity-photos")
      refute has_element?(lv, "#activity-photos-add")
      refute has_element?(lv, "#photos-waiting")
    end
  end

  describe "Waiting, for a team admin" do
    test "lists the photos that wait, checked, and accepts the checked ones", ctx do
      [first, second, third] = waiting(ctx, 3)
      {:ok, lv, _html} = live(ctx.admin, overview(ctx.team, ctx.activity))

      assert has_element?(lv, "#photos-waiting h2", "Waiting")
      assert has_element?(lv, "#photos-checked", "3 checked")
      assert has_element?(lv, "#photos-accept", "Accept 3")
      assert count(lv, "#photos-waiting-grid > li") == 3
      assert has_element?(lv, "#photo-#{first.id}-check[checked]")
      # A tile opens the viewer, which shows the whole photo.
      assert has_element?(lv, ~s|#photo-#{first.id}-tile a[href="#{view(ctx.team, first)}"]|)
      # They wait, so the team sees the map still.
      assert has_element?(lv, "#activity-map")
      refute has_element?(lv, "#activity-photos")

      lv
      |> form("#photos-waiting-form", %{"photo_ids" => [first.id, second.id]})
      |> render_change()

      assert has_element?(lv, "#photos-checked", "2 checked")
      assert has_element?(lv, "#photos-accept", "Accept 2")
      refute has_element?(lv, "#photo-#{third.id}-check[checked]")

      html =
        lv
        |> form("#photos-waiting-form", %{"photo_ids" => [first.id, second.id]})
        |> render_submit()

      assert html =~ "2 photos accepted."
      assert count(lv, "#activity-photos > li") == 2
      assert count(lv, "#photos-waiting-grid > li") == 1
      # The one left cleared stays cleared.
      refute has_element?(lv, "#photo-#{third.id}-check[checked]")
      assert has_element?(lv, "#photos-accept[disabled]", "Accept")

      assert Repo.reload!(first).status == :accepted
      assert Repo.reload!(third).status == :waiting
    end

    test "Delete takes the checked ones for good, behind a confirm", ctx do
      [first, second] = waiting(ctx, 2)
      {:ok, lv, _html} = live(ctx.admin, overview(ctx.team, ctx.activity))

      assert has_element?(
               lv,
               ~s|#photos-delete[data-confirm="Delete 2 photos? They are gone for good."]|
             )

      lv |> form("#photos-waiting-form", %{"photo_ids" => [first.id]}) |> render_change()

      assert has_element?(
               lv,
               ~s|#photos-delete[data-confirm="Delete 1 photo? It is gone for good."]|
             )

      assert lv |> element("#photos-delete") |> render_click() =~ "1 photo deleted."

      assert Repo.reload(first) == nil
      assert Repo.reload(second)
      assert count(lv, "#photos-waiting-grid > li") == 1
    end

    test "a team admin's own photos never wait", ctx do
      accepted(ctx, 1)
      {:ok, lv, _html} = live(ctx.admin, overview(ctx.team, ctx.activity))
      refute has_element?(lv, "#photos-waiting")
    end
  end

  describe "a member's own photos that wait" do
    test "only they see them, with Delete", ctx do
      [first, second] = waiting(ctx, 2)
      {:ok, lv, _html} = live(ctx.as_cam, overview(ctx.team, ctx.activity))

      assert has_element?(lv, "#photos-own", "2 of your photos are waiting for a team admin.")
      assert has_element?(lv, "#photos-own", "Only you and team admins see them.")
      refute has_element?(lv, "#photos-waiting")
      refute has_element?(lv, "#photos-accept")

      assert lv |> element("#photo-#{first.id}-delete") |> render_click() =~ "Photo deleted."
      assert Repo.reload(first) == nil
      assert has_element?(lv, "#photos-own", "1 of your photos is waiting for a team admin.")
      assert has_element?(lv, "#photo-#{second.id}")

      # Nobody else on the team sees them, on the page or by the viewer's address.
      {:ok, lv, _html} = live(ctx.as_noor, overview(ctx.team, ctx.activity))
      refute has_element?(lv, "#photos-own")
      refute has_element?(lv, "#photo-#{second.id}")

      {:ok, lv, _html} = live(ctx.as_noor, view(ctx.team, second))
      refute has_element?(lv, "#photo-viewer")
    end

    test "a member cannot send a team admin's events", ctx do
      [photo] = waiting(ctx, 1)
      {:ok, lv, _html} = live(ctx.as_cam, overview(ctx.team, ctx.activity))

      for {event, params} <- [
            {"accept-photos", %{"photo_ids" => [to_string(photo.id)]}},
            {"accept-photo", %{"id" => to_string(photo.id)}},
            {"delete-photos", %{}}
          ] do
        render_hook(lv, event, params)
      end

      assert %ActivityPhoto{status: :waiting} = Repo.reload!(photo)
    end

    test "a member cannot delete another member's photo", ctx do
      [photo] = accepted(ctx, 1)
      {:ok, lv, _html} = live(ctx.as_noor, view(ctx.team, photo))

      refute has_element?(lv, "#photo-viewer-delete")
      render_hook(lv, "delete-photo", %{"id" => to_string(photo.id)})
      assert Repo.reload(photo)
    end
  end

  describe "the viewer" do
    test "opens over the Overview, and goes through the photos the team sees", ctx do
      [first, second, third] = accepted(ctx, 3)
      {:ok, lv, _html} = live(ctx.as_noor, overview(ctx.team, ctx.activity))
      refute has_element?(lv, "#photo-viewer")

      lv |> element("#activity-photo-#{first.id} a") |> render_click()
      assert_patch(lv, view(ctx.team, first))

      assert has_element?(lv, "#photo-viewer[phx-hook=PhotoViewer]")
      assert has_element?(lv, "#photo-viewer-title", "Photo 1 of 3")
      # Focus opens on the title, so an arrow key leaves Close as it is.
      assert has_element?(lv, "#photo-viewer-title[autofocus][tabindex='-1']")
      assert has_element?(lv, ~s|#photo-viewer-image[alt="Photo from Cameron Ruiz"]|)
      assert has_element?(lv, "#photo-viewer-added", "Cameron Ruiz")
      refute has_element?(lv, "#photo-viewer-posting")
      assert has_element?(lv, "#photo-viewer-previous[disabled]")

      lv |> element("#photo-viewer-next") |> render_click()
      assert_patch(lv, view(ctx.team, second))
      assert has_element?(lv, "#photo-viewer-title", "Photo 2 of 3")

      lv |> element("#photo-viewer-next") |> render_click()
      assert_patch(lv, view(ctx.team, third))
      assert has_element?(lv, "#photo-viewer-next[disabled]")

      lv |> element("#photo-viewer-previous") |> render_click()
      assert_patch(lv, view(ctx.team, second))

      # Close goes back to the Overview, which stayed under it.
      lv |> element("#photo-viewer-close") |> render_click()
      assert_patch(lv, overview(ctx.team, ctx.activity))
      refute has_element?(lv, "#photo-viewer")
      assert count(lv, "#activity-photos > li") == 3
    end

    test "a member has no actions on someone else's photo, and Delete on their own", ctx do
      [photo] = accepted(ctx, 1)

      {:ok, lv, _html} = live(ctx.as_noor, view(ctx.team, photo))
      refute has_element?(lv, "#photo-viewer-actions")

      {:ok, lv, _html} = live(ctx.as_cam, view(ctx.team, photo))
      assert has_element?(lv, "#photo-viewer-delete", "Delete photo")
      refute has_element?(lv, "#photo-viewer-download")

      lv |> element("#photo-viewer-delete") |> render_click()
      assert_patch(lv, overview(ctx.team, ctx.activity))
      assert Repo.reload(photo) == nil
      refute has_element?(lv, "#activity-photos")
    end

    test "a team admin downloads the original", ctx do
      [_first, second] = accepted(ctx, 2)

      {:ok, lv, _html} = live(ctx.admin, view(ctx.team, second))
      assert has_element?(lv, "#photo-viewer-title", "Photo 2 of 2")
      assert has_element?(lv, ~s|#photo-viewer-download[href*="size=original"][download]|)
      assert has_element?(lv, "#photo-viewer-delete")
    end

    test "a waiting photo goes through the waiting ones, and a team admin accepts it there",
         ctx do
      accepted(ctx, 1)
      [first, second] = waiting(ctx, 2)

      {:ok, lv, _html} = live(ctx.admin, view(ctx.team, first))
      assert has_element?(lv, "#photo-viewer-title", "Waiting photo 1 of 2")

      assert lv |> element("#photo-viewer-accept", "Accept photo") |> render_click() =~
               "1 photo accepted."

      # On to the next one that waits.
      assert_patch(lv, view(ctx.team, second))
      assert has_element?(lv, "#photo-viewer-title", "Waiting photo 1 of 1")
      assert Repo.reload!(first).status == :accepted

      lv |> element("#photo-viewer-delete") |> render_click()
      assert_patch(lv, overview(ctx.team, ctx.activity))
      assert Repo.reload(second) == nil
      refute has_element?(lv, "#photos-waiting")
      assert count(lv, "#activity-photos > li") == 2
    end

    test "an address for a photo that is gone opens the Overview alone", ctx do
      [photo] = accepted(ctx, 1)
      gone = ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}?photo=#{photo.id + 1000}"

      {:ok, lv, _html} = live(ctx.admin, gone)
      refute has_element?(lv, "#photo-viewer")
      assert count(lv, "#activity-photos > li") == 1

      {:ok, lv, _html} =
        live(ctx.admin, ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}?photo=abc")

      refute has_element?(lv, "#photo-viewer")
    end

    test "a team admin viewing as a member changes nothing", ctx do
      [photo] = waiting(ctx, 1)
      as_cam = post(ctx.admin, ~p"/teams/#{ctx.team}/members/#{ctx.cam.id}/view-as")

      {:ok, lv, _html} = live(recycle(as_cam), overview(ctx.team, ctx.activity))
      assert has_element?(lv, "#photos-own", "1 of your photos is waiting")

      assert lv |> element("#photo-#{photo.id}-delete") |> render_click() =~
               "viewing as Cameron Ruiz, so nothing is saved"

      assert Repo.reload(photo)
    end
  end

  # One event, `:photos_changed`, from the operations that add, accept, and delete.
  describe "someone else changes the photos" do
    test "an open Overview shows a photo accepted or deleted elsewhere", ctx do
      [first, second] = accepted(ctx, 2)
      [waits] = waiting(ctx, 1)
      {:ok, lv, _html} = live(ctx.as_noor, overview(ctx.team, ctx.activity))
      assert count(lv, "#activity-photos > li") == 2

      admin = %{team_admin?: true}
      assert :ok = DeleteActivityPhoto.call(ctx.team, first, admin)
      assert count(lv, "#activity-photos > li") == 1
      assert has_element?(lv, "#activity-photo-#{second.id}")

      {:ok, 1} =
        AcceptActivityPhotos.call(
          ctx.team,
          ctx.activity,
          [waits.id],
          user_fixture(),
          DateTime.utc_now()
        )

      assert count(lv, "#activity-photos > li") == 2
      assert has_element?(lv, "#activity-photo-#{waits.id}")
    end

    test "an open viewer closes when its photo is deleted elsewhere", ctx do
      [first, second] = accepted(ctx, 2)
      {:ok, lv, _html} = live(ctx.as_noor, view(ctx.team, first))
      assert has_element?(lv, "#photo-viewer-title", "Photo 1 of 2")

      # Another photo going keeps the viewer open, and counts again.
      assert :ok = DeleteActivityPhoto.call(ctx.team, second, %{team_admin?: true})
      assert has_element?(lv, "#photo-viewer-title", "Photo 1 of 1")

      assert :ok = DeleteActivityPhoto.call(ctx.team, first, %{team_admin?: true})
      assert_patch(lv, overview(ctx.team, ctx.activity))
      refute has_element?(lv, "#photo-viewer")
      assert has_element?(lv, "#flash-info", "That photo was deleted.")
    end

    test "deleting in the viewer still steps to the next photo", ctx do
      [first, second] = accepted(ctx, 2)
      {:ok, lv, _html} = live(ctx.admin, view(ctx.team, first))

      lv |> element("#photo-viewer-delete") |> render_click()
      assert_patch(lv, view(ctx.team, second))
      assert has_element?(lv, "#photo-viewer-title", "Photo 1 of 1")
    end
  end
end
