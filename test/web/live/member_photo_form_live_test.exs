defmodule Web.MemberPhotoFormLiveTest do
  use Web.ConnCase
  use Oban.Testing, repo: App.Repo, engine: Oban.Engines.Lite

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Adapter.D4H
  alias App.Model.ChangeSetRow
  alias App.Model.Member
  alias App.Model.MemberPhoto
  alias App.Model.PhotoAsk
  alias App.Operation.AcceptMemberPhoto
  alias App.Operation.AddOwnPhoto
  alias App.Operation.AskForPhoto
  alias App.Operation.DeclineMemberPhoto
  alias App.RecordsStub
  alias App.Repo
  alias App.Worker.DeleteFilesWorker
  alias Web.PhotoAskLinks

  # Change photo (#1028): a team admin takes or selects a member's photo, places it, and
  # saves it, on a D4H team and on a Records team. The page asks the team's records for
  # the photo as it opens; RecordsStub answers none.
  setup %{conn: conn} do
    %{user: user, team: team} =
      user_with_team_fixture(%{team: %{member_photos_enabled: true, d4h_access_key: "team-key"}})

    riley = member_fixture(team, %{name: "Riley Okafor", has_photo: false})
    stub_ok()
    %{conn: log_in_user(conn, user), team: team, riley: riley}
  end

  defp stub_ok, do: RecordsStub.stub(&reply/3)

  # D4H answers a photo with its document, Records with the member.
  defp reply(_method, "/documents", _body),
    do: {200, %{"id" => 9, "targetResource" => %{"id" => 70}}}

  defp reply(_method, _path, _body), do: {200, RecordsStub.member_json(77)}

  # From the ID Card tab, where Save photo and Cancel go back to.
  defp add_path(team, member), do: ~p"/teams/#{team}/members/#{member.id}/photo?#{[from: "card"]}"

  defp pick(lv, bytes, name \\ "face.png") do
    lv
    |> file_input("#photo-form", :file, [%{name: name, content: bytes, type: "image/png"}])
    |> render_upload(name)
  end

  defp size(bytes) do
    image = Image.from_binary!(bytes)
    {Image.width(image), Image.height(image)}
  end

  test "opens for the member with the guide, then places the photo picked", %{
    conn: conn,
    team: team,
    riley: riley
  } do
    {:ok, lv, _html} = live(conn, add_path(team, riley))

    assert has_element?(lv, ~s|.breadcrumbs a[href="#{~p"/teams/#{team}/members"}"]|, "Members")
    assert has_element?(lv, "h1", "Change Riley Okafor's photo")
    refute has_element?(lv, "#photo-member")
    refute has_element?(lv, "#photo-lead")
    # No photo yet: nothing on the card now, and nothing to remove.
    refute has_element?(lv, "#photo-now")
    refute has_element?(lv, "#remove-photo")

    # What works: one good example and 4 rules. What does not: 5 examples.
    assert has_element?(lv, ~s|#photo-guide-good img[src*="photo-guide-good"]|)

    assert lv
           |> render()
           |> Floki.parse_fragment!()
           |> Floki.find("#photo-guide-good li")
           |> length() == 4

    assert has_element?(lv, "#photo-guide-good li", "A plain, light wall behind you")

    assert lv
           |> render()
           |> Floki.parse_fragment!()
           |> Floki.find("#photo-guide-bad > li")
           |> length() == 5

    assert has_element?(lv, "#photo-guide-bad li", "Busy background")

    # The box takes a photo dropped on it, and both buttons open the one input, which
    # takes images only.
    assert has_element?(lv, "#photo-pick[phx-drop-target]")
    assert has_element?(lv, "#photo-drop", "Drop a photo here, or paste one.")
    assert has_element?(lv, "#photo-take[data-photo-pick=camera]", "Take a photo")
    assert has_element?(lv, "#photo-select[data-photo-pick=file]", "Select a photo")
    assert has_element?(lv, ~s|#photo-pick input[type=file][accept="image/*"]|)
    refute has_element?(lv, "#photo-save")
    # Cancel goes back to the member's ID Card tab, where saving lands too.
    card = ~p"/teams/#{team}/members/#{riley.id}/card"
    assert has_element?(lv, ~s|#photo-cancel[href="#{card}"]|, "Cancel")

    pick(lv, png_fixture(800, 600))

    # The photo comes back as a JPEG the browser can show, to place under the oval, in
    # the box's place, with the tools under it.
    assert has_element?(lv, ~s|#photo-placed .photo-place img[src^="data:image/jpeg;base64,"]|)
    assert has_element?(lv, "#photo-placed .photo-place-oval")
    assert has_element?(lv, "#photo-place-hint", "Move or zoom it so the face fills the oval.")
    assert has_element?(lv, "#photo-zoom[type=range]")
    assert has_element?(lv, "#photo-rotate-left", "Left")
    assert has_element?(lv, "#photo-rotate-right", "Right")
    refute has_element?(lv, "#photo-drop")
    refute has_element?(lv, "#photo-guide")

    # The panel: the square as the card will show it, then Save photo and Cancel.
    assert has_element?(
             lv,
             ~s|#photo-place-1-taken-wrap[data-preview="photo-place-1-taken-preview"]|
           )

    assert has_element?(lv, "#photo-place-1-taken-preview img")
    assert has_element?(lv, "#photo-save-section", "It becomes Riley's photo.")
    assert has_element?(lv, "#photo-save", "Save photo")
    assert has_element?(lv, ~s|#photo-save-section #photo-cancel[href="#{card}"]|)

    # Another photo, picked with the buttons that picked this one, replaces it.
    assert has_element?(lv, "#photo-take-another[data-photo-pick=camera]", "Take another photo")
    assert has_element?(lv, "#photo-select-another[data-photo-pick=file]", "Select another photo")
    pick(lv, png_fixture(600, 800), "other.png")
    assert has_element?(lv, "#photo-place-2-taken")
    refute has_element?(lv, "#photo-place-1-taken")
  end

  test "Take a photo on a computer: the camera, its frame placed like any photo", %{
    conn: conn,
    team: team,
    riley: riley
  } do
    {:ok, lv, _html} = live(conn, add_path(team, riley))

    assert has_element?(
             lv,
             ~s|#photo-pick[phx-hook="PhotoPick"] #photo-camera[phx-update=ignore]|
           )

    assert has_element?(lv, "#photo-camera [data-camera][hidden] video[playsinline][muted]")
    assert has_element?(lv, "#photo-camera .photo-place-oval")

    assert has_element?(
             lv,
             "#photo-camera-hint",
             "Have them face the camera, with their face in the oval."
           )

    assert has_element?(lv, "#photo-camera-shoot[data-camera-action=shoot]", "Take photo")
    assert has_element?(lv, "#photo-camera-cancel[data-camera-action=cancel]", "Cancel")

    frame = 1920 |> Image.new!(1080, color: :steelblue) |> Image.write!(:memory, suffix: ".jpg")

    lv
    |> file_input("#photo-form", :file, [
      %{name: "camera.jpg", content: frame, type: "image/jpeg"}
    ])
    |> render_upload("camera.jpg")

    assert has_element?(lv, ~s|#photo-placed .photo-place img[width="1920"][height="1080"]|)
    assert has_element?(lv, "#photo-camera [data-camera][hidden]")

    lv
    |> form("#photo-form")
    |> render_submit()
    |> follow_redirect(conn, ~p"/teams/#{team}/members/#{riley.id}/card")

    assert Repo.reload!(riley).has_photo
  end

  test "no camera, or no permission: a toast, and Select a photo", %{
    conn: conn,
    team: team,
    riley: riley
  } do
    {:ok, lv, _html} = live(conn, add_path(team, riley))
    render_hook(lv, "camera-failed", %{})

    assert has_element?(lv, "#flash-error", "The camera did not start.")
    assert has_element?(lv, "#flash-error", "Select a photo instead.")
    assert has_element?(lv, "#photo-select", "Select a photo")
  end

  test "Save photo sends a D4H team's as the member's profile document, and the ID Card tab shows it",
       %{conn: conn, team: team, riley: riley} do
    stub_ok()

    {:ok, card, _html} = live(conn, ~p"/teams/#{team}/members/#{riley.id}/card")
    assert has_element?(card, "#no-photo", "Riley Okafor has no photo. An ID card needs one.")
    assert has_element?(card, ~s|#add-photo[href="#{add_path(team, riley)}"]|, "Add a photo")
    refute has_element?(card, "#issue")

    {:ok, lv, _html} = live(conn, add_path(team, riley))
    pick(lv, png_fixture(800, 600))

    {:ok, card, html} =
      lv
      |> form("#photo-form")
      |> render_submit(%{
        "photo" => %{"turns" => "1", "x" => "0.5", "y" => "0.4", "side" => "0.5"}
      })
      |> follow_redirect(conn, ~p"/teams/#{team}/members/#{riley.id}/card")

    assert html =~ "Photo saved."

    assert_received {:records, "POST", "/documents", {:multipart, body}}
    assert body =~ ~s|name="profile"\r\n\r\ntrue|
    assert body =~ ~s|name="targetResourceType"\r\n\r\nMember|
    assert body =~ ~s|name="targetResourceId"\r\n\r\n#{riley.d4h_member_id}|
    assert body =~ ~s|name="title"\r\n\r\nPhoto|
    assert body =~ ~s|filename="photo.jpg"|

    [row] = Repo.all(ChangeSetRow)
    assert {row.action, row.status, row.member_id} == {:set_member_photo, :applied, riley.id}
    assert row.d4h_record_id == riley.d4h_member_id
    assert is_integer(row.new_value["size"])

    # Set with no download, and its time versions the photo's URL.
    riley = Repo.reload!(riley)
    assert riley.has_photo
    assert %DateTime{} = riley.photo_changed_at

    refute has_element?(card, "#no-photo")
    version = DateTime.to_unix(riley.photo_changed_at)
    image = ~p"/teams/#{team}/members/#{riley.id}/image?#{[v: version]}"
    assert has_element?(card, ~s|#member-head img[src="#{image}"]|)

    assert has_element?(
             card,
             ~s|#member-change-photo[href="#{~p"/teams/#{team}/members/#{riley.id}/photo"}"]|,
             "Change photo"
           )
  end

  test "a Records team's photo still goes as the image: the placed square, as a JPEG", %{
    conn: conn
  } do
    %{user: user, team: team} =
      records_team_with_user_fixture(%{d4h_access_key: "sdr_key", member_photos_enabled: true})

    member = member_fixture(team, %{name: "Casey New", has_photo: false})
    stub_ok()

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(add_path(team, member))
    pick(lv, png_fixture(800, 600))

    lv
    |> form("#photo-form")
    |> render_submit(%{"photo" => %{"turns" => "0", "x" => "0.5", "y" => "0.5", "side" => "0.5"}})

    path = "/members/#{member.d4h_member_id}/image"
    assert_received {:records, "PUT", ^path, {:bytes, <<0xFF, 0xD8, 0xFF, _rest::binary>> = jpeg}}
    assert size(jpeg) == {300, 300}
    assert Repo.reload!(member).has_photo
  end

  # The photo is the URL's member's, found through the team: the form names nobody.
  test "another team's member cannot be opened, or named by the form", %{
    conn: conn,
    team: team,
    riley: riley
  } do
    stub_ok()
    other = member_fixture(team_fixture(%{member_photos_enabled: true}), %{name: "Other Team"})

    assert_raise Ecto.NoResultsError, fn -> live(conn, add_path(team, other)) end

    {:ok, lv, _html} = live(conn, add_path(team, riley))
    refute has_element?(lv, "#photo-member")
    pick(lv, png_fixture(600, 600))
    render_submit(lv, "save", %{"member_id" => to_string(other.id)})

    refute Repo.reload!(other).photo_changed_at
    assert Repo.reload!(riley).photo_changed_at
  end

  test "saving with no photo asks for one", %{conn: conn, team: team, riley: riley} do
    {:ok, lv, _html} = live(conn, add_path(team, riley))
    assert render_submit(lv, "save", %{}) =~ "Take a photo, or select one."
  end

  test "a file that is not a photo says so, and the buttons are ready for another", %{
    conn: conn,
    team: team,
    riley: riley
  } do
    {:ok, lv, _html} = live(conn, add_path(team, riley))

    pick(lv, "%PDF-1.7 not a photo")

    assert has_element?(lv, "#flash-error", "Select a photo. SAR Duty cannot read this file.")
    assert has_element?(lv, "#photo-drop #photo-take")
    refute has_element?(lv, "#photo-placed")
    refute has_element?(lv, "#photo-reading")
  end

  test "while another photo reads, the first stays placed, out of sight", %{
    conn: conn,
    team: team,
    riley: riley
  } do
    {:ok, lv, _html} = live(conn, add_path(team, riley))
    pick(lv, png_fixture(800, 600))
    assert has_element?(lv, "#photo-placed #photo-place-1-taken")

    lv
    |> file_input("#photo-form", :file, [
      %{name: "next.png", content: png_fixture(600, 600), type: "image/png"}
    ])
    |> render_upload("next.png", 50)

    assert has_element?(lv, "#photo-reading", "Reading the photo…")
    assert has_element?(lv, "#photo-placed.hidden #photo-place-1-taken")
    assert has_element?(lv, ".cert-layout-panel.hidden #photo-place-1-taken-preview")
  end

  test "a refusal names who refused, and the photo stays to send again", %{
    conn: conn,
    team: team,
    riley: riley
  } do
    RecordsStub.stub(fn _method, _path, _body -> {403, %{"title" => "Forbidden"}} end)

    {:ok, lv, _html} = live(conn, add_path(team, riley))
    pick(lv, png_fixture(600, 600))
    html = lv |> form("#photo-form") |> render_submit()

    assert html =~ D4H.error_text(team, %D4H.Error{status: 403, message: "Forbidden (403)"})
    assert has_element?(lv, "#photo-placed")
    refute Repo.reload!(riley).has_photo
    assert [%ChangeSetRow{status: :failed}] = Repo.all(ChangeSetRow)
  end

  # A member adds their own photo (#1029): it waits for a team admin, and nothing
  # reaches the team's records until one accepts it.
  describe "a member adding their own" do
    setup %{conn: conn} do
      %{team: team, member: cam, user: user} =
        member_with_login_fixture(%{name: "Cameron Ruiz", has_photo: true})

      team =
        team
        |> Ecto.Changeset.change(member_photos_enabled: true, name: "Coast Range SAR")
        |> Repo.update!()

      %{conn: log_in_user(conn, user), team: team, cam: cam}
    end

    defp add(conn, team, placed \\ %{}) do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/photo")
      pick(lv, png_fixture(800, 600))

      lv
      |> form("#photo-form")
      |> render_submit(%{"photo" => placed})
      |> follow_redirect(conn, ~p"/teams/#{team}/me")
    end

    test "the camera speaks to them, and a camera that fails says so", %{
      conn: conn,
      team: team
    } do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/photo")

      assert has_element?(
               lv,
               "#photo-camera-hint",
               "Face the camera, with your face in the oval."
             )

      assert has_element?(lv, "#photo-camera-shoot", "Take photo")
      render_hook(lv, "camera-failed", %{})
      assert has_element?(lv, "#flash-error", "The camera did not start.")
    end

    test "the page is theirs: no Member box, and their own words", %{conn: conn, team: team} do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/photo")

      refute has_element?(lv, "#photo-member")
      refute has_element?(lv, "#photo-declined")

      assert has_element?(
               lv,
               "#photo-lead",
               "Coast Range SAR puts it on your ID card. A team admin checks it first."
             )

      assert has_element?(lv, ~s|#photo-cancel[href="#{~p"/teams/#{team}/me"}"]|)

      assert has_element?(
               lv,
               ~s|.breadcrumbs a[href="#{~p"/teams/#{team}/me"}"]|,
               "Your membership"
             )

      pick(lv, png_fixture(800, 600))
      assert has_element?(lv, "#photo-place-hint", "Move or zoom it so your face fills the oval.")
      assert has_element?(lv, "#photo-save", "Add photo")
    end

    test "it waits with where they placed it, and their ID card keeps the old photo", %{
      conn: conn,
      team: team,
      cam: cam
    } do
      {:ok, lv, html} =
        add(conn, team, %{"turns" => "1", "x" => "0.5", "y" => "0.4", "side" => "0.5"})

      # The toast: its first sentence, then the rest under it.
      assert html =~ "Photo added."
      assert has_element?(lv, "#flash-info", "A team admin checks it.")
      # Your membership shows it beside the card it is for.
      assert has_element?(lv, "#own-photo-waiting", "Your new photo is waiting for a team admin.")
      assert has_element?(lv, "#change-photo", "Change photo")

      assert [%{status: :waiting} = photo] = Repo.all(MemberPhoto)
      assert {photo.team_id, photo.member_id} == {team.id, cam.id}
      assert {photo.turns, photo.x, photo.y, photo.side} == {1, 0.5, 0.4, 0.5}
      # The photo as taken is kept, with its size, for a team admin to place again.
      assert {photo.width, photo.height} == {800, 600}
      assert photo |> AddOwnPhoto.bytes() |> size() == {800, 600}

      # Nothing went to the team's records: the member's photo is as it was.
      refute_received {:records, _method, _path, _body}
      assert Repo.all(ChangeSetRow) == []
      cam = Repo.reload!(cam)
      assert cam.has_photo
      refute cam.photo_changed_at
    end

    test "a second one replaces the first, file and all", %{conn: conn, team: team} do
      add(conn, team)
      [first] = Repo.all(MemberPhoto)

      add(conn, team, %{"turns" => "2"})

      assert [%{status: :waiting, turns: 2} = second] = Repo.all(MemberPhoto)
      assert second.id != first.id
      assert AddOwnPhoto.bytes(first) == nil
      assert is_binary(AddOwnPhoto.bytes(second))
    end

    test "a store that refuses the photo keeps nothing, and the photo stays to try again", %{
      conn: conn,
      team: team
    } do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/photo")
      pick(lv, png_fixture(800, 600))
      App.FileStoreOff.turn_off()

      lv |> form("#photo-form") |> render_submit()

      assert has_element?(lv, "#flash-error", "SAR Duty could not keep the photo. Try again.")
      assert has_element?(lv, "#photo-save", "Add photo")
      assert Repo.all(MemberPhoto) == []
    end

    test "a decline of their last photo shows above the examples, with its message", %{
      conn: conn,
      team: team,
      cam: cam
    } do
      member_photo_fixture(cam, %{
        status: :declined,
        decline_message: "Try by the hall's white wall.",
        decided_at: DateTime.utc_now()
      })

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/photo")

      assert has_element?(lv, "#photo-declined", "Your last photo was declined.")

      assert has_element?(
               lv,
               "#photo-declined-message",
               "A team admin: “Try by the hall's white wall.”"
             )

      # It goes once they add another.
      add(conn, team)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/photo")
      refute has_element?(lv, "#photo-declined")
    end

    test "the photo is always of the person logged in, whatever the URL or the form says", %{
      conn: conn,
      team: team,
      cam: cam
    } do
      other = member_fixture(team, %{name: "Sam Rivera"})

      # Another member's Change photo is a team admin's.
      assert_error_sent 404, fn -> live(conn, add_path(team, other)) end

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/photo")
      assert has_element?(lv, "#photo-lead", "puts it on your ID card")
      refute has_element?(lv, "#download-photo")
      refute has_element?(lv, "#remove-photo")
      pick(lv, png_fixture(600, 600))
      render_submit(lv, "save", %{"member_id" => to_string(other.id)})

      assert [%{member_id: member_id}] = Repo.all(MemberPhoto)
      assert member_id == cam.id
    end

    test "another member's id in the query string still opens their own page", %{
      conn: conn,
      team: team,
      cam: cam
    } do
      other = member_fixture(team, %{name: "Sam Rivera", has_photo: true})
      member_photo_fixture(other)

      {:ok, lv, _html} =
        live(conn, ~p"/teams/#{team}/me/photo?#{[id: other.id, waiting: 1, from: "card"]}")

      assert has_element?(lv, "h1", "Change your photo")
      refute has_element?(lv, "#remove-photo")
      pick(lv, png_fixture(600, 600))
      render_submit(lv, "save", %{})

      waiting = MemberPhoto |> Repo.all() |> Enum.sort_by(& &1.id)

      assert Enum.map(waiting, &{&1.member_id, &1.status}) == [
               {other.id, :waiting},
               {cam.id, :waiting}
             ]

      refute_received {:records, _method, _path, _body}
      assert Repo.all(ChangeSetRow) == []
    end

    test "with a photo, the page says Change your photo and shows it", %{conn: conn, team: team} do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/photo")

      assert has_element?(lv, "h1", "Change your photo")
      assert has_element?(lv, "#photo-now", "On your ID card now")
      assert has_element?(lv, "#photo-now-image[alt='Your photo']")
    end

    test "on a team with ID cards off the page promises no card", %{conn: conn, team: team} do
      team |> Ecto.Changeset.change(id_cards_enabled: false) |> Repo.update!()
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/photo")

      assert has_element?(
               lv,
               "#photo-lead",
               "Coast Range SAR uses it as your photo. A team admin checks it first."
             )

      assert has_element?(lv, "#photo-now h2", "Photo now")

      pick(lv, png_fixture(800, 600))
      assert has_element?(lv, "#photo-preview-section h2", "New photo")
      assert has_element?(lv, "#photo-preview-section", "How your photo will look.")

      assert has_element?(
               lv,
               "#photo-save-section",
               "A team admin checks it before it becomes your photo."
             )

      refute lv |> element("#photo-form") |> render() =~ "ID card"
    end

    # The events a member may send are the page's listed ones (docs/members.md).
    test "the page is the member's own, and viewing as them only looks" do
      assert Web.UserAuth.page_access(Web.MePhotoLive) == :member

      assert Web.UserAuth.view_events(Web.MePhotoLive) == [
               "validate",
               "clean-up",
               "camera-failed"
             ]

      assert Web.UserAuth.page_access(Web.MemberPhotoLive) == :admin
    end
  end

  test "a team admin viewing as a member sees the member's page, and nothing is saved", %{
    conn: conn,
    team: team,
    riley: riley
  } do
    conn = conn |> post(~p"/teams/#{team}/members/#{riley}/view-as") |> recycle()

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/photo")
    assert has_element?(lv, "#photo-lead", "A team admin checks it first.")
    pick(lv, png_fixture(600, 600))

    lv |> form("#photo-form") |> render_submit()

    assert has_element?(
             lv,
             "#flash-error",
             "You're viewing as Riley Okafor, so nothing is saved."
           )

    assert Repo.all(MemberPhoto) == []
  end

  test "a team admin's own photo needs no check, from Your membership too", %{conn: conn} do
    %{team: team, member: alex, user: user} =
      member_with_login_fixture(%{name: "Alex Chen", d4h_permission: 0, has_photo: false})

    team =
      team
      |> Ecto.Changeset.change(member_photos_enabled: true, d4h_access_key: "team-key")
      |> Repo.update!()

    stub_ok()
    conn = log_in_user(conn, user)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/photo")
    # Nobody checks it, so the page does not say a team admin does.
    refute has_element?(lv, "#photo-lead")
    pick(lv, png_fixture(600, 600))
    assert has_element?(lv, "#photo-save", "Save photo")

    {:ok, _lv, html} =
      lv
      |> form("#photo-form")
      |> render_submit()
      |> follow_redirect(conn, ~p"/teams/#{team}/me")

    assert html =~ "Photo saved."
    assert Repo.reload!(alex).has_photo
    assert Repo.all(MemberPhoto) == []
  end

  defp queues_delete(photo, fun) do
    keys = for shape <- [:taken, :cleaned], do: MemberPhoto.file_key(photo, shape)

    Oban.Testing.with_testing_mode(:manual, fn ->
      fun.()
      assert_enqueued(worker: DeleteFilesWorker, args: %{keys: keys})
    end)

    assert is_binary(AddOwnPhoto.bytes(photo))
    assert :ok = perform_job(DeleteFilesWorker, %{keys: keys})
    assert AddOwnPhoto.bytes(photo) == nil
  end

  test "a replaced, declined, or accepted photo queues its files' delete", %{
    team: team,
    riley: riley
  } do
    user = App.AccountsFixtures.user_fixture()
    now = DateTime.utc_now()
    {:ok, taken} = 800 |> png_fixture(600) |> Service.MemberPhoto.prepare()
    placed = {0, %{x: 0.5, y: 0.5, side: 1.0}}

    first = member_photo_fixture(riley)
    queues_delete(first, fn -> assert {:ok, _} = AddOwnPhoto.call(riley, taken, placed) end)

    second = MemberPhoto.waiting_for_member(riley)

    queues_delete(second, fn ->
      assert {:ok, _} = DeclineMemberPhoto.call(team, second, nil, user, now)
    end)

    third = member_photo_fixture(riley)

    queues_delete(third, fn ->
      assert {:ok, _} = AcceptMemberPhoto.call(team, third, placed, false, user, now)
    end)
  end

  # Fix the framing (#1029), from the ID card tab's banner: the photo a member added
  # opens here for a team admin to move, and saving accepts it.
  describe "Fix the framing" do
    setup %{team: team} do
      cam = member_fixture(team, %{name: "Cameron Ruiz", has_photo: true})
      photo = member_photo_fixture(cam, %{turns: 1, x: 0.5, y: 0.4, side: 0.5})
      %{cam: cam, photo: photo, path: Web.MemberPhotoLive.waiting_path(team, cam)}
    end

    test "opens the waiting photo where the member placed it, with no other to pick", %{
      conn: conn,
      team: team,
      cam: cam,
      path: path
    } do
      {:ok, lv, _html} = live(conn, path)

      assert has_element?(lv, "h1", "Cameron Ruiz's new photo")
      assert has_element?(lv, ".breadcrumbs", "New photo")
      assert has_element?(lv, "#photo-placed")
      assert has_element?(lv, ~s|#photo-form input[name="photo[turns]"][value="1"]|)
      assert has_element?(lv, ~s|#photo-form input[name="photo[y]"][value="0.4"]|)
      assert has_element?(lv, ~s|#photo-form input[name="photo[side]"][value="0.5"]|)
      assert has_element?(lv, "#photo-save", "Accept photo")

      # The photo is the member's: a team admin moves it, and picks no other.
      refute has_element?(lv, "#photo-another")
      refute has_element?(lv, "#photo-form input[type=file]")

      assert has_element?(
               lv,
               ~s|#photo-cancel[href="#{~p"/teams/#{team}/members/#{cam.id}/card"}"]|
             )
    end

    test "saving accepts it as placed now, and goes back to the ID card tab", %{
      conn: conn,
      team: team,
      cam: cam,
      photo: photo,
      path: path
    } do
      stub_ok()
      {:ok, lv, _html} = live(conn, path)

      {:ok, card, html} =
        lv
        |> form("#photo-form")
        |> render_submit(%{
          "photo" => %{"turns" => "0", "x" => "0.5", "y" => "0.5", "side" => "0.5"}
        })
        |> follow_redirect(conn, ~p"/teams/#{team}/members/#{cam.id}/card")

      assert html =~ "Photo accepted."
      refute has_element?(card, "#photo-waiting")
      refute has_element?(card, "#card-tab-count")

      assert %{status: :accepted} = Repo.reload!(photo)
      assert AddOwnPhoto.bytes(photo) == nil
      assert_received {:records, "POST", "/documents", {:multipart, _body}}
      assert Repo.reload!(cam).photo_changed_at
    end

    test "a cleaned-up photo shows as it is, and saving accepts it whole", %{
      conn: conn,
      team: team
    } do
      App.CleanUpStandIn.turn_on()
      stub_ok()
      jo = member_fixture(team, %{name: "Jo Park", has_photo: true})

      photo =
        member_photo_fixture(jo, %{
          clean_up: true,
          cleaned_width: 300,
          cleaned_height: 300,
          turns: 1,
          x: 0.3,
          y: 0.3,
          side: 0.5
        })

      {:ok, lv, _html} = live(conn, Web.MemberPhotoLive.waiting_path(team, jo))

      assert has_element?(lv, ~s|#photo-placed img.photo-cleaned[width="300"][height="300"]|)
      assert has_element?(lv, "#photo-place-hint", "Cleaned up and ready.")
      assert has_element?(lv, "#photo-clean-up[checked]")
      refute has_element?(lv, "#photo-zoom")
      refute has_element?(lv, ~s|#photo-placed input[name^="photo["]|)

      lv |> element("#photo-clean-up") |> render_click()
      assert has_element?(lv, ~s|#photo-placed .photo-place img[width="800"][height="600"]|)
      assert has_element?(lv, ~s|#photo-form input[name="photo[side]"][value="1.0"]|)
      lv |> element("#photo-clean-up") |> render_click()

      lv
      |> form("#photo-form")
      |> render_submit(%{
        "photo" => %{"turns" => "1", "x" => "0.3", "y" => "0.3", "side" => "0.5"}
      })
      |> follow_redirect(conn, ~p"/teams/#{team}/members/#{jo.id}/card")

      assert %{status: :accepted, clean_up: true, turns: 0, x: 0.5, y: 0.5, side: 1.0} =
               Repo.reload!(photo)
    end

    test "with nothing waiting, it goes back to the ID card tab and says so", %{
      conn: conn,
      team: team,
      cam: cam,
      photo: photo,
      path: path
    } do
      photo |> Ecto.Changeset.change(status: :declined) |> Repo.update!()
      card = ~p"/teams/#{team}/members/#{cam.id}/card"

      assert {:error, {:live_redirect, %{to: ^card, flash: flash}}} = live(conn, path)
      assert Phoenix.Flash.get(flash, :error) =~ "This photo is no longer waiting."
    end

    test "a store that does not give the photo says to try again, and the photo waits", %{
      conn: conn,
      team: team,
      cam: cam,
      photo: photo,
      path: path
    } do
      {:ok, lv, _html} = live(conn, path)
      App.FileStoreOff.turn_off()

      lv |> form("#photo-form") |> render_submit()

      assert has_element?(lv, "#flash-error", "SAR Duty could not read the photo. Try again.")
      assert Repo.reload!(photo).status == :waiting

      card = ~p"/teams/#{team}/members/#{cam.id}/card"
      assert {:error, {:live_redirect, %{to: ^card, flash: flash}}} = live(conn, path)
      assert Phoenix.Flash.get(flash, :error) == "SAR Duty could not read the photo. Try again."
    end

    test "one decided while the page is open is not accepted", %{
      conn: conn,
      team: team,
      cam: cam,
      photo: photo,
      path: path
    } do
      {:ok, lv, _html} = live(conn, path)
      # The page's live check as it opens may move it; accepting would move it again.
      changed_at = Repo.reload!(cam).photo_changed_at
      photo |> Ecto.Changeset.change(status: :declined) |> Repo.update!()

      lv
      |> form("#photo-form")
      |> render_submit()
      |> follow_redirect(conn, ~p"/teams/#{team}/members/#{cam.id}/card")

      assert %{status: :declined} = Repo.reload!(photo)
      assert Repo.reload!(cam).photo_changed_at == changed_at
      refute_received {:records, _method, _path, _body}
    end
  end

  # The link in the email that asks for a photo (#1030): no login, for one member.
  describe "from an ask's link" do
    setup %{team: team, riley: riley} do
      # Member logins are off on this team, and the link works all the same.
      refute team.member_logins
      team = team |> Ecto.Changeset.change(name: "Coast Range SAR") |> Repo.update!()
      asker = App.AccountsFixtures.user_fixture()
      {:ok, [ask]} = AskForPhoto.call(team, asker, [riley.id], [], DateTime.utc_now())
      %{conn: build_conn(), team: team, ask: ask, link: PhotoAskLinks.path(ask)}
    end

    test "opens Add a photo for the member with no login, and nothing else", %{
      conn: conn,
      link: link
    } do
      {:ok, lv, _html} = live(conn, link)

      assert has_element?(lv, "h1", "Add a photo")
      assert has_element?(lv, "#photo-team", "Coast Range SAR")

      assert has_element?(
               lv,
               "#photo-lead",
               "Coast Range SAR puts it on your ID card. A team admin checks it first."
             )

      assert has_element?(lv, "#photo-take", "Take a photo")

      assert has_element?(
               lv,
               "#photo-camera-hint",
               "Face the camera, with your face in the oval."
             )

      render_hook(lv, "camera-failed", %{})
      assert has_element?(lv, "#flash-error", "The camera did not start.")
      # No Member box, no trail into the team, and nowhere for Cancel to go.
      refute has_element?(lv, "#photo-member")
      refute has_element?(lv, ".breadcrumbs")
      refute has_element?(lv, "#photo-cancel")
    end

    test "on a team with ID cards off the link and its last page promise no card", %{
      conn: conn,
      team: team,
      link: link
    } do
      team |> Ecto.Changeset.change(id_cards_enabled: false) |> Repo.update!()
      {:ok, lv, _html} = live(conn, link)

      assert has_element?(
               lv,
               "#photo-lead",
               "Coast Range SAR uses it as your photo. A team admin checks it first."
             )

      pick(lv, png_fixture(800, 600))
      lv |> form("#photo-form") |> render_submit()

      assert has_element?(
               lv,
               "#photo-link-done",
               "A team admin checks it before it becomes your photo."
             )
    end

    test "the photo waits for a team admin, is that member's whatever the form says, and the ask closes",
         %{conn: conn, team: team, riley: riley, ask: ask, link: link} do
      other = member_fixture(team, %{has_photo: false})
      {:ok, lv, _html} = live(conn, link)
      pick(lv, png_fixture(800, 600))
      assert has_element?(lv, "#photo-save", "Add photo")

      html =
        lv
        |> form("#photo-form")
        |> render_submit(%{"member_id" => to_string(other.id), "photo" => %{"turns" => "1"}})

      assert html =~ "Photo added"
      assert has_element?(lv, "#photo-link-done", "A team admin checks it")
      refute has_element?(lv, "#photo-form")

      assert [%MemberPhoto{status: :waiting, turns: 1} = waiting] = Repo.all(MemberPhoto)
      assert waiting.member_id == riley.id
      assert is_binary(AddOwnPhoto.bytes(waiting))
      refute Repo.reload!(riley).has_photo
      assert Repo.reload!(ask).closed_at

      # The ask closed, so the link stops.
      {:ok, lv, _html} = live(conn, link)
      assert has_element?(lv, "h1", "This link no longer works")
      assert has_element?(lv, "#photo-link-ended", "Ask a team admin for a new one.")
      refute has_element?(lv, "#photo-form")
    end

    test "a team admin adding the photo closes the ask, and the link stops", %{
      conn: conn,
      team: team,
      riley: riley,
      ask: ask,
      link: link
    } do
      stub_ok()
      %{user: admin} = user_with_team_fixture()
      manager_fixture(team, %{email: admin.email})
      admin_conn = log_in_user(build_conn(), admin)

      {:ok, lv, _html} = live(admin_conn, add_path(team, riley))
      pick(lv, png_fixture(600, 600))

      lv
      |> form("#photo-form")
      |> render_submit()
      |> follow_redirect(admin_conn, ~p"/teams/#{team}/members/#{riley.id}/card")

      assert Repo.reload!(ask).closed_at
      {:ok, lv, _html} = live(conn, link)
      assert has_element?(lv, "h1", "This link no longer works")
    end

    test "an ask that closes while the page is open saves nothing", %{
      conn: conn,
      riley: riley,
      link: link
    } do
      {:ok, lv, _html} = live(conn, link)
      pick(lv, png_fixture(800, 600))
      PhotoAsk.close_for_member(riley, DateTime.utc_now())

      html = lv |> form("#photo-form") |> render_submit()

      assert html =~ "This link no longer works"
      assert Repo.all(MemberPhoto) == []
    end

    test "two saves that both read the ask open keep the first photo", %{riley: riley, ask: ask} do
      {:ok, photo} = 800 |> png_fixture(600) |> Service.MemberPhoto.prepare()
      placed = {0, %{x: 0.5, y: 0.5, side: 1.0}}
      ask = PhotoAsk.get_open(ask.id)

      assert {:ok, first} = AddOwnPhoto.call(riley, photo, placed, nil, ask)
      assert AddOwnPhoto.call(riley, photo, placed, nil, ask) == {:error, :ended}
      assert [%MemberPhoto{id: id}] = Repo.all(MemberPhoto)
      assert id == first.id
    end

    test "a link over 30 days old no longer works, and one that was never a link is not found",
         %{conn: conn, ask: ask} do
      old =
        Phoenix.Token.sign(Web.Endpoint, "photo ask", ask.id,
          signed_at: System.system_time(:second) - 31 * 24 * 60 * 60
        )

      {:ok, lv, _html} = live(conn, ~p"/photos/#{old}")
      assert has_element?(lv, "h1", "This link no longer works")

      assert_error_sent 404, fn -> live(conn, ~p"/photos/not-a-token") end
    end

    test "with Member photos off the link no longer works", %{conn: conn, team: team, link: link} do
      team |> Ecto.Changeset.change(member_photos_enabled: false) |> Repo.update!()
      {:ok, lv, _html} = live(conn, link)
      assert has_element?(lv, "h1", "This link no longer works")
    end
  end

  # Clean up (#1031) is off unless a test turns its stand-in on, as production is until
  # the function exists.
  test "with Clean up off nothing mentions it, and nothing is asked of it", %{
    conn: conn,
    team: team,
    riley: riley
  } do
    {:ok, lv, _html} = live(conn, add_path(team, riley))

    # The guide is part 1's: the first test checks its rules and examples.
    assert has_element?(lv, "#photo-guide-good li", "A plain, light wall behind you")
    refute has_element?(lv, "#photo-clean-up-line")

    pick(lv, png_fixture(800, 600))

    # Placed as taken at once: no wait, no switch, no warning, and no toast, which a
    # call to Clean up while it is off would have left.
    assert has_element?(lv, ~s|#photo-placed .photo-place img[width="800"][height="600"]|)
    assert has_element?(lv, "#photo-place-hint", "Move or zoom it so the face fills the oval.")
    refute has_element?(lv, "#photo-cleaning")
    refute has_element?(lv, "#photo-clean-up")
    refute has_element?(lv, "#photo-warnings")
    refute has_element?(lv, "#flash-error")
    refute render(lv) =~ "Clean up"
  end

  describe "with Clean up available" do
    alias App.CleanUpStandIn

    # The buttons under the photo, in order: `{id, leads?}`.
    # The buttons that pick another photo, then the panel's, and whether each is green.
    defp buttons(lv) do
      lv
      |> render()
      |> Floki.parse_fragment!()
      |> Floki.find("#photo-another .btn, #photo-save-section .btn")
      |> Enum.map(fn button ->
        [id] = Floki.attribute(button, "id")
        [class] = Floki.attribute(button, "class")
        {id, class =~ "btn-success"}
      end)
    end

    defp pick_and_clean_up(lv, bytes \\ png_fixture(800, 600)) do
      pick(lv, bytes)
      render_async(lv)
    end

    defp records_team(conn) do
      %{user: user, team: team} =
        records_team_with_user_fixture(%{d4h_access_key: "sdr_key", member_photos_enabled: true})

      member = member_fixture(team, %{name: "Casey New", has_photo: false})
      stub_ok()
      %{conn: log_in_user(conn, user), team: team, member: member}
    end

    test "the guide takes any background, and says what Clean up does", %{
      conn: conn,
      team: team,
      riley: riley
    } do
      CleanUpStandIn.turn_on()
      {:ok, lv, _html} = live(conn, add_path(team, riley))

      rules = lv |> render() |> Floki.parse_fragment!() |> Floki.find("#photo-guide-good li")
      assert length(rules) == 4
      assert has_element?(lv, "#photo-guide-good li", "Any background. SAR Duty removes it.")
      refute has_element?(lv, "#photo-guide-good li", "A plain, light wall behind you")

      bad = lv |> render() |> Floki.parse_fragment!() |> Floki.find("#photo-guide-bad > li")
      assert length(bad) == 4
      refute has_element?(lv, "#photo-guide-bad li", "Busy background")

      assert has_element?(
               lv,
               "#photo-clean-up-line",
               "SAR Duty cleans it up: it removes the background and centres the face. You see the result before you save it."
             )
    end

    test "the page says Cleaning up… over the photo, alone, while it waits",
         %{conn: conn, team: team, riley: riley} do
      test = self()

      CleanUpStandIn.turn_on(
        answer: fn _jpeg, :member ->
          send(test, {:cleaning_up, self()})

          receive do
            :answer -> CleanUpStandIn.found(1)
          end
        end
      )

      {:ok, lv, _html} = live(conn, add_path(team, riley))
      pick(lv, png_fixture(800, 600))

      assert_receive {:cleaning_up, clean_up}
      assert has_element?(lv, "#photo-cleaning.busy-photo img[src^='data:image/jpeg']")
      assert has_element?(lv, "#photo-cleaning", "Cleaning up…")
      refute has_element?(lv, "#photo-drop")
      refute has_element?(lv, "#photo-placed")
      refute has_element?(lv, "#photo-guide")

      send(clean_up, :answer)
      render_async(lv)

      refute has_element?(lv, "#photo-cleaning")
      assert has_element?(lv, "#photo-placed")
    end

    test "the cleaned-up photo shows as it is, with the switch on, and off places the photo as taken",
         %{
           conn: conn,
           team: team,
           riley: riley
         } do
      CleanUpStandIn.turn_on()
      {:ok, lv, _html} = live(conn, add_path(team, riley))
      pick_and_clean_up(lv)

      # The stand-in's centred square of an 800 × 600 photo.
      assert has_element?(lv, ~s|#photo-placed img.photo-cleaned[width="600"][height="600"]|)
      assert has_element?(lv, "#photo-placed img.photo-cleaned[alt='The photo, cleaned up']")
      refute has_element?(lv, "#photo-placed .photo-place")
      refute has_element?(lv, "#photo-placed .photo-place-oval")
      refute has_element?(lv, ~s|#photo-placed input[name^="photo["]|)

      for tool <- ~w(zoom rotate-left rotate-right),
          do: refute(has_element?(lv, "#photo-#{tool}"))

      assert has_element?(lv, "#photo-place-hint", "Cleaned up and ready.")
      assert has_element?(lv, "#photo-clean-up[role=switch][checked]")
      assert has_element?(lv, "label[for=photo-clean-up]", "Clean up")

      assert has_element?(
               lv,
               "#photo-clean-up-hint",
               "Removes the background and centres the face. Turn it off to use the photo as it is."
             )

      refute has_element?(lv, "#photo-warnings")

      assert buttons(lv) == [
               {"photo-take-another", false},
               {"photo-select-another", false},
               {"photo-save", true},
               {"photo-cancel", false}
             ]

      lv |> element("#photo-clean-up") |> render_click()

      assert has_element?(lv, ~s|#photo-placed .photo-place img[width="800"][height="600"]|)
      assert has_element?(lv, "#photo-placed .photo-place-oval")
      refute has_element?(lv, "#photo-placed .photo-cleaned")
      refute has_element?(lv, "#photo-clean-up[checked]")
      assert has_element?(lv, "#photo-place-hint", "Move or zoom it so the face fills the oval.")

      for tool <- ~w(zoom rotate-left rotate-right),
          do: assert(has_element?(lv, "#photo-#{tool}"))

      lv |> element("#photo-clean-up") |> render_click()
      assert has_element?(lv, ~s|#photo-placed img.photo-cleaned[width="600"][height="600"]|)
      refute has_element?(lv, "#photo-zoom")

      # Another photo starts Clean up again.
      pick(lv, png_fixture(800, 600), "other.png")
      assert has_element?(lv, "#photo-cleaning", "Cleaning up…")
      refute has_element?(lv, "#photo-clean-up")
    end

    test "Save photo sends what the switch shows, and the cleaned-up photo whole", %{conn: conn} do
      # A 300 × 300 cleaned-up photo of one 800 × 600 as taken: the size says which went.
      CleanUpStandIn.turn_on(answer: fn _jpeg, :member -> CleanUpStandIn.found(1) end)
      %{conn: conn, team: team, member: member} = records_team(conn)
      path = "/members/#{member.d4h_member_id}/image"

      {:ok, lv, _html} = live(conn, add_path(team, member))
      pick_and_clean_up(lv)

      # A form that names a square is not cropped: the cleaned-up photo is finished.
      lv
      |> form("#photo-form")
      |> render_submit(%{
        "photo" => %{"turns" => "1", "x" => "0.3", "y" => "0.3", "side" => "0.5"}
      })

      assert_received {:records, "PUT", ^path, {:bytes, cleaned}}
      assert size(cleaned) == {300, 300}

      {:ok, lv, _html} = live(conn, add_path(team, member))
      pick_and_clean_up(lv)
      lv |> element("#photo-clean-up") |> render_click()
      lv |> form("#photo-form") |> render_submit()

      assert_received {:records, "PUT", ^path, {:bytes, taken}}
      assert size(taken) == {600, 600}
      # A team admin's photo does not wait, so nothing is kept.
      assert Repo.all(MemberPhoto) == []
    end

    test "more than 1 face warns, picking another leads, and Save photo still works", %{
      conn: conn
    } do
      CleanUpStandIn.turn_on(answer: fn _jpeg, :member -> CleanUpStandIn.found(2) end)
      %{conn: conn, team: team, member: member} = records_team(conn)

      {:ok, lv, _html} = live(conn, add_path(team, member))
      pick_and_clean_up(lv)

      assert has_element?(lv, "#photo-warnings.banner-warning", "2 faces found")
      assert has_element?(lv, "#photo-warning-faces", "Take one with only the member in it.")
      refute has_element?(lv, "#photo-place-hint")

      assert buttons(lv) == [
               {"photo-take-another", true},
               {"photo-select-another", true},
               {"photo-save", false},
               {"photo-cancel", false}
             ]

      assert has_element?(lv, "#photo-save", "Save photo")
      assert has_element?(lv, "#photo-clean-up[checked]")

      lv
      |> form("#photo-form")
      |> render_submit()
      |> follow_redirect(conn, ~p"/teams/#{team}/members/#{member.id}/card")

      assert Repo.reload!(member).has_photo
    end

    test "no face warns, with the cleaned-up photo as it is", %{
      conn: conn,
      team: team,
      riley: riley
    } do
      CleanUpStandIn.turn_on(answer: fn _jpeg, :member -> CleanUpStandIn.found(0) end)
      {:ok, lv, _html} = live(conn, add_path(team, riley))
      pick_and_clean_up(lv)

      assert has_element?(lv, "#photo-warnings", "No face found")

      assert has_element?(
               lv,
               "#photo-warning-no-face",
               "Select another photo, or turn off Clean up and place it yourself."
             )

      assert has_element?(lv, "#photo-placed img.photo-cleaned")

      assert [
               {"photo-take-another", true},
               {"photo-select-another", true},
               {"photo-save", false} | _cancel
             ] = buttons(lv)
    end

    test "a dark photo warns, after what the faces say", %{conn: conn, team: team, riley: riley} do
      CleanUpStandIn.turn_on(answer: fn _jpeg, :member -> CleanUpStandIn.found(3) end)
      dark = 800 |> Image.new!(600, color: [12, 12, 12]) |> Image.write!(:memory, suffix: ".png")

      {:ok, lv, _html} = live(conn, add_path(team, riley))
      pick_and_clean_up(lv, dark)

      warnings = lv |> render() |> Floki.parse_fragment!() |> Floki.find("#photo-warnings p")

      assert Enum.flat_map(warnings, &Floki.attribute(&1, "id")) ==
               ["photo-warning-faces", "photo-warning-dark"]

      assert has_element?(lv, "#photo-warnings .banner-title", "Check this photo")
      assert has_element?(lv, "#photo-warning-faces", "3 faces found.")

      assert has_element?(
               lv,
               "#photo-warning-dark",
               "Too dark. Take another in daylight or a bright room."
             )

      assert has_element?(lv, "#photo-placed img.photo-cleaned")

      # The warnings are about the photo, so they stay with the switch off.
      lv |> element("#photo-clean-up") |> render_click()
      assert has_element?(lv, "#photo-warning-dark")
    end

    test "an error gives the toast, and the photo is placed as taken", %{
      conn: conn,
      team: team,
      riley: riley
    } do
      stub_ok()
      CleanUpStandIn.turn_on(answer: fn _jpeg, :member -> {:error, :unreachable} end)
      {:ok, lv, _html} = live(conn, add_path(team, riley))
      pick_and_clean_up(lv)

      assert has_element?(lv, "#flash-error", "Clean up did not answer.")
      assert has_element?(lv, "#flash-error", "Place the photo yourself.")
      assert has_element?(lv, ~s|#photo-placed .photo-place img[width="800"][height="600"]|)
      assert has_element?(lv, "#photo-place-hint", "Move or zoom it so the face fills the oval.")
      refute has_element?(lv, "#photo-clean-up")
      refute has_element?(lv, "#photo-warnings")

      assert [_take, {"photo-select-another", false}, {"photo-save", true} | _cancel] =
               buttons(lv)

      lv
      |> form("#photo-form")
      |> render_submit()
      |> follow_redirect(conn, ~p"/teams/#{team}/members/#{riley.id}/card")

      assert Repo.reload!(riley).has_photo
    end

    test "a timeout gives the same toast", %{conn: conn, team: team, riley: riley} do
      CleanUpStandIn.turn_on(
        timeout: 20,
        answer: fn _jpeg, :member ->
          Process.sleep(5_000)
          CleanUpStandIn.found(1)
        end
      )

      {:ok, lv, _html} = live(conn, add_path(team, riley))
      pick_and_clean_up(lv)

      assert has_element?(lv, "#flash-error", "Clean up did not answer.")
      assert has_element?(lv, ~s|#photo-placed .photo-place img[width="800"][height="600"]|)
      refute has_element?(lv, "#photo-clean-up")
    end

    test "a cleaned-up photo that cannot be read gives the toast too", %{
      conn: conn,
      team: team,
      riley: riley
    } do
      CleanUpStandIn.turn_on(
        answer: fn _jpeg, :member -> {:ok, %{bytes: "not a photo", faces: 1}} end
      )

      {:ok, lv, _html} = live(conn, add_path(team, riley))
      pick_and_clean_up(lv)

      assert has_element?(lv, "#flash-error", "Clean up did not answer.")
      refute has_element?(lv, "#photo-clean-up")
    end

    defp stub_original(member) do
      test = self()
      path = "/members/#{member.d4h_member_id}/image"

      Req.Test.stub(D4H, fn
        %{method: "GET", request_path: "/v3/team/" <> rest} = conn ->
          cond do
            !String.ends_with?(rest, path) ->
              Req.Test.json(conn, %{"results" => [], "totalSize" => 0, "page" => 0})

            conn.query_string =~ "size=ORIGINAL" ->
              Plug.Conn.send_resp(conn, 200, png_fixture(640, 480))

            true ->
              Plug.Conn.send_resp(conn, 200, png_fixture(200, 150))
          end

        conn ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          send(test, {:records, conn.method, conn.request_path, body})
          Req.Test.json(conn, RecordsStub.member_json(77))
      end)
    end

    test "Clean up this photo cleans up the photo the member has, and Save photo saves it",
         %{conn: conn} do
      test = self()

      CleanUpStandIn.turn_on(
        answer: fn jpeg, :member ->
          send(test, {:cleaning_up, self(), size(jpeg)})

          receive do
            :answer -> CleanUpStandIn.found(1)
          end
        end
      )

      %{conn: conn, team: team, member: member} = records_team(conn)
      stub_original(member)
      {:ok, lv, _html} = live(conn, add_path(team, member))

      assert has_element?(lv, "#photo-now #download-photo", "Download original photo")
      lv |> element("#photo-now #clean-up-photo", "Clean up this photo") |> render_click()

      assert_receive {:cleaning_up, clean_up, {640, 480}}
      assert has_element?(lv, "#photo-cleaning.busy-photo img[src^='data:image/jpeg']")
      assert has_element?(lv, "#photo-cleaning", "Cleaning up…")
      refute has_element?(lv, "#photo-now")

      send(clean_up, :answer)
      render_async(lv)

      assert has_element?(lv, ~s|#photo-placed img.photo-cleaned[width="300"][height="300"]|)
      assert has_element?(lv, "#photo-clean-up[role=switch][checked]")
      assert has_element?(lv, "#photo-save", "Save photo")

      lv
      |> form("#photo-form")
      |> render_submit()
      |> follow_redirect(conn, ~p"/teams/#{team}/members/#{member.id}/card")

      path = "/members/#{member.d4h_member_id}/image"
      assert_received {:records, "PUT", "/v3/team/" <> put_path, cleaned}
      assert String.ends_with?(put_path, path)
      assert size(cleaned) == {300, 300}
    end

    test "Clean up this photo says to try again when the team's records do not answer",
         %{conn: conn} do
      CleanUpStandIn.turn_on()
      %{conn: conn, team: team, member: member} = records_team(conn)
      stub_original(member)
      {:ok, lv, _html} = live(conn, add_path(team, member))

      Req.Test.stub(D4H, &Req.Test.transport_error(&1, :timeout))
      lv |> element("#clean-up-photo") |> render_click()

      assert has_element?(lv, "#flash-error", "SAR Duty could not read the photo. Try again.")
      assert has_element?(lv, "#clean-up-photo")
    end

    test "no Clean up this photo for a member with no photo, or on a member's own page",
         %{conn: conn, team: team, riley: riley} do
      CleanUpStandIn.turn_on()
      {:ok, lv, _html} = live(conn, add_path(team, riley))
      refute has_element?(lv, "#clean-up-photo")

      %{team: own_team, user: user} = member_with_login_fixture(%{has_photo: true})
      own_team |> Ecto.Changeset.change(member_photos_enabled: true) |> Repo.update!()
      {:ok, lv, _html} = live(log_in_user(conn, user), ~p"/teams/#{own_team}/me/photo")
      assert has_element?(lv, "#photo-now")
      refute has_element?(lv, "#clean-up-photo")
    end
  end

  describe "a member adding their own, with Clean up available" do
    alias App.CleanUpStandIn

    setup %{conn: conn} do
      %{team: team, member: cam, user: user} =
        member_with_login_fixture(%{name: "Cameron Ruiz", has_photo: true})

      team = team |> Ecto.Changeset.change(member_photos_enabled: true) |> Repo.update!()
      %{conn: log_in_user(conn, user), team: team, cam: cam}
    end

    defp open_and_pick(conn, team) do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/photo")
      pick(lv, png_fixture(800, 600))
      render_async(lv)
      lv
    end

    test "the words are theirs", %{conn: conn, team: team} do
      CleanUpStandIn.turn_on(answer: fn _jpeg, :member -> CleanUpStandIn.found(2) end)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/me/photo")

      assert has_element?(
               lv,
               "#photo-clean-up-line",
               "SAR Duty cleans it up: it removes the background and centres your face. You see the result before anyone else does."
             )

      pick(lv, png_fixture(800, 600))
      render_async(lv)

      refute has_element?(lv, "#photo-place-hint")
      assert has_element?(lv, "#photo-placed img.photo-cleaned[alt='Your photo, cleaned up']")

      assert has_element?(
               lv,
               "#photo-clean-up-hint",
               "Removes the background and centres your face. Turn it off to use your photo as it is."
             )

      assert has_element?(lv, "#photo-warnings", "2 faces found")
      assert has_element?(lv, "#photo-warning-faces", "Take one with only you in it.")

      assert has_element?(lv, "#photo-select-another.btn-success", "Select another photo")
      assert has_element?(lv, "#photo-save", "Add photo")
    end

    test "the waiting photo keeps both, that the switch was on, and the cleaned-up one whole", %{
      conn: conn,
      team: team,
      cam: cam
    } do
      CleanUpStandIn.turn_on()
      lv = open_and_pick(conn, team)

      lv
      |> form("#photo-form")
      |> render_submit(%{
        "photo" => %{"turns" => "0", "x" => "0.5", "y" => "0.4", "side" => "0.5"}
      })
      |> follow_redirect(conn, ~p"/teams/#{team}/me")

      assert [%{status: :waiting, clean_up: true} = photo] = Repo.all(MemberPhoto)
      assert photo.member_id == cam.id
      assert {photo.width, photo.height} == {800, 600}
      assert {photo.cleaned_width, photo.cleaned_height} == {600, 600}
      # The form named a square, but a cleaned-up photo is finished: the whole of it.
      assert {photo.turns, photo.x, photo.y, photo.side} == {0, 0.5, 0.5, 1.0}
      assert photo |> AddOwnPhoto.bytes(:taken) |> size() == {800, 600}
      assert photo |> AddOwnPhoto.bytes(:cleaned) |> size() == {600, 600}

      placed = get(conn, ~p"/teams/#{team}/members/#{photo.member_id}/photo/waiting?shape=placed")
      assert placed |> response(200) |> size() == {600, 600}

      cleaned =
        get(conn, ~p"/teams/#{team}/members/#{photo.member_id}/photo/waiting?shape=cleaned")

      assert cleaned |> response(200) |> size() == {600, 600}
    end

    test "with the switch off it keeps both all the same, and that it was off", %{
      conn: conn,
      team: team
    } do
      CleanUpStandIn.turn_on()
      lv = open_and_pick(conn, team)
      lv |> element("#photo-clean-up") |> render_click()

      lv
      |> form("#photo-form")
      |> render_submit()
      |> follow_redirect(conn, ~p"/teams/#{team}/me")

      assert [%{status: :waiting, clean_up: false} = photo] = Repo.all(MemberPhoto)
      assert {photo.cleaned_width, photo.cleaned_height} == {600, 600}
      assert photo |> AddOwnPhoto.bytes(:cleaned) |> size() == {600, 600}

      # The square is cut from the photo as taken: its whole shorter side.
      placed = get(conn, ~p"/teams/#{team}/members/#{photo.member_id}/photo/waiting?shape=placed")
      assert placed |> response(200) |> size() == {600, 600}
    end

    test "a warning does not stop Add photo", %{conn: conn, team: team} do
      CleanUpStandIn.turn_on(answer: fn _jpeg, :member -> CleanUpStandIn.found(0) end)
      lv = open_and_pick(conn, team)
      assert has_element?(lv, "#photo-warning-no-face")

      lv
      |> form("#photo-form")
      |> render_submit()
      |> follow_redirect(conn, ~p"/teams/#{team}/me")

      assert [%{status: :waiting, clean_up: true}] = Repo.all(MemberPhoto)
    end

    test "when Clean up does not answer, the photo waits as taken, with no cleaned-up copy", %{
      conn: conn,
      team: team
    } do
      CleanUpStandIn.turn_on(answer: fn _jpeg, :member -> {:error, :unreachable} end)
      lv = open_and_pick(conn, team)

      assert has_element?(lv, "#flash-error", "Place your photo yourself.")

      lv
      |> form("#photo-form")
      |> render_submit()
      |> follow_redirect(conn, ~p"/teams/#{team}/me")

      assert [%{status: :waiting, clean_up: false, cleaned_width: nil} = photo] =
               Repo.all(MemberPhoto)

      assert AddOwnPhoto.bytes(photo, :cleaned) == nil
      assert is_binary(AddOwnPhoto.bytes(photo, :taken))
    end
  end

  # Change photo is on every team, Member photos on or not, from the member's Actions, and goes
  # back to the member's page.
  describe "on a team with Member photos off" do
    setup %{conn: conn} do
      %{user: user, team: team} = records_team_with_user_fixture(%{d4h_access_key: "sdr_key"})
      member = member_fixture(team, %{name: "Casey New", has_photo: false})
      stub_ok()
      %{conn: log_in_user(conn, user), team: team, member: member}
    end

    test "Change photo is in the member's Actions", %{conn: conn, team: team, member: member} do
      {:ok, page, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}")
      photo_path = ~p"/teams/#{team}/members/#{member.id}/photo"
      assert has_element?(page, ~s|#member-actions #member-change-photo[href="#{photo_path}"]|)
    end

    test "the photo goes as the placed square, and back to the member's page", %{
      conn: conn,
      team: team,
      member: member
    } do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/photo")
      member_page = ~p"/teams/#{team}/members/#{member.id}"
      assert has_element?(lv, ~s|#photo-cancel[href="#{member_page}"]|)
      pick(lv, png_fixture(800, 600))

      {:ok, _page, html} =
        lv
        |> form("#photo-form")
        |> render_submit(%{
          "photo" => %{"turns" => "0", "x" => "0.5", "y" => "0.5", "side" => "0.5"}
        })
        |> follow_redirect(conn, member_page)

      assert html =~ "Casey New: Photo saved."
      path = "/members/#{member.d4h_member_id}/image"
      assert_received {:records, "PUT", ^path, {:bytes, <<0xFF, 0xD8, _rest::binary>> = jpeg}}
      assert size(jpeg) == {300, 300}

      [row] = Repo.all(ChangeSetRow)
      assert {row.action, row.status} == {:set_member_photo, :applied}
      saved = Repo.reload!(member)
      assert saved.has_photo
      assert %DateTime{} = saved.photo_changed_at
    end

    # The team's records have a photo of the member.
    defp stub_photo(member) do
      path = "/members/#{member.d4h_member_id}/image"

      Req.Test.stub(D4H, fn
        %{method: "GET", request_path: "/v3/team/" <> rest} = conn ->
          if String.ends_with?(rest, path),
            do: Plug.Conn.send_resp(conn, 200, png_fixture(640, 480)),
            else: Req.Test.json(conn, %{"results" => [], "totalSize" => 0, "page" => 0})

        conn ->
          Req.Test.json(conn, RecordsStub.member_json(77))
      end)
    end

    test "the page asks the team's records for the photo, then has its original and Remove photo",
         %{conn: conn, team: team, member: member} do
      stub_photo(member)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/photo")

      assert Repo.reload!(member).has_photo
      photo = ~p"/teams/#{team}/members/#{member.id}/image"
      original = ~p"/teams/#{team}/members/#{member.id}/image/original"
      assert has_element?(lv, "#photo-now", "On the ID card now")
      assert has_element?(lv, ~s|#photo-now-image[src^="#{photo}"]|)
      assert has_element?(lv, ~s|#download-photo[href="#{original}"]|)
      refute has_element?(lv, "#clean-up-photo")
      # Red: it deletes the photo from the team's records.
      assert has_element?(lv, "#remove-photo.btn-danger")
    end

    test "on a team with ID cards off the page names no card", %{
      conn: conn,
      team: team,
      member: member
    } do
      team |> Ecto.Changeset.change(id_cards_enabled: false) |> Repo.update!()
      stub_photo(member)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/photo")
      first = Member.first_name(member)

      assert has_element?(lv, "#photo-now h2", "Photo now")
      assert has_element?(lv, ~s|#remove-photo[data-confirm="Remove #{member.name}'s photo?"]|)

      pick(lv, png_fixture(800, 600))
      assert has_element?(lv, "#photo-preview-section", "How #{first}'s photo will look.")
      assert has_element?(lv, "#photo-save-section", "It becomes #{first}'s photo.")
      refute lv |> element("#photo-form") |> render() =~ "ID card"
    end

    test "a team admin removes a photo, and back to the member's page", %{
      conn: conn,
      team: team,
      member: member
    } do
      member |> Ecto.Changeset.change(has_photo: true) |> Repo.update!()
      RecordsStub.stub(&reply/3, %{"/members/#{member.d4h_member_id}/image" => [%{"id" => 1}]})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/photo")

      {:ok, _page, html} =
        lv |> element("#remove-photo") |> render_click() |> follow_redirect(conn)

      assert html =~ "Casey New: Photo removed."
      path = "/members/#{member.d4h_member_id}/image"
      assert_received {:records, "DELETE", ^path, nil}
      refute Repo.reload!(member).has_photo
    end

    test "a photo removed in the team's records shows as none", %{
      conn: conn,
      team: team,
      member: member
    } do
      member |> Ecto.Changeset.change(has_photo: true) |> Repo.update!()
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/photo")

      refute has_element?(lv, "#photo-now")
      refute has_element?(lv, "#download-photo")
      refute has_element?(lv, "#remove-photo")
      refute Repo.reload!(member).has_photo
    end

    test "a member's own Change photo is not found", %{conn: conn, team: team} do
      assert_raise Web.Status.NotFound, fn -> live(conn, ~p"/teams/#{team}/me/photo") end
    end
  end
end
