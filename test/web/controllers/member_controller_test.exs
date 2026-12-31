defmodule Web.MemberControllerTest do
  use Web.ConnCase

  import App.DataFixtures

  alias App.Adapter.FileStore
  alias App.Model.Member
  alias App.Operation.CheckMemberPhoto
  alias App.Repo

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    %{conn: log_in_user(conn, user), user: user, team: team, member: member_fixture(team)}
  end

  test "sends the member's photo cropped square", %{conn: conn, team: team, member: member} do
    Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 200, png_fixture(640, 480)))

    conn = get(conn, ~p"/teams/#{team}/members/#{member.id}/image")

    image = conn |> response(200) |> Image.from_binary!()
    assert {Image.width(image), Image.height(image)} == {480, 480}
  end

  test "sends the original photo, uncropped, as a download named for the member (#1028)",
       %{conn: conn, team: team, member: member} do
    photo = png_fixture(2400, 1800)

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)
      assert conn.query_params["size"] == "ORIGINAL"

      conn
      |> Plug.Conn.put_resp_content_type("image/png", nil)
      |> Plug.Conn.send_resp(200, photo)
    end)

    conn = get(conn, ~p"/teams/#{team}/members/#{member.id}/image/original")

    assert response(conn, 200) == photo
    assert get_resp_header(conn, "content-type") == ["image/png"]
    assert get_resp_header(conn, "content-security-policy") == ["sandbox"]

    assert get_resp_header(conn, "content-disposition") == [
             ~s(attachment; filename="#{member.name}.png")
           ]
  end

  test "the original is a 404 when D4H has no photo (a 204)",
       %{conn: conn, team: team, member: member} do
    Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 204, ""))

    assert conn |> get(~p"/teams/#{team}/members/#{member.id}/image/original") |> response(404)
  end

  test "sends a member's certificate", %{conn: conn, team: team, member: member} do
    award = certificate_award_fixture(team, member)

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      assert conn.request_path =~ "/documents/77/download"

      conn
      |> Plug.Conn.put_resp_content_type("image/jpeg", nil)
      |> Plug.Conn.send_resp(200, "jpeg")
    end)

    conn = get(conn, ~p"/teams/#{team}/members/#{member.id}/certificates/#{award.id}")
    assert response(conn, 200) == "jpeg"

    assert get_resp_header(conn, "content-disposition") == [
             ~s(inline; filename="Standard First Aid.jpg")
           ]
  end

  test "another member's certificate is a 404", %{conn: conn, team: team, member: member} do
    award = certificate_award_fixture(team, member_fixture(team))

    assert_error_sent 404, fn ->
      get(conn, ~p"/teams/#{team}/members/#{member.id}/certificates/#{award.id}")
    end
  end

  test "answers 404 when D4H has no photo, so the header shows initials",
       %{conn: conn, team: team, member: member} do
    Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 404, ""))

    assert conn |> get(~p"/teams/#{team}/members/#{member.id}/image") |> response(404)
  end

  # SAR Duty keeps a copy of each photo on a team with ID cards or Member photos on, so
  # a page of photos makes no D4H call (#110).
  describe "the copy (#110)" do
    setup %{team: team, member: member} do
      team = team |> Ecto.Changeset.change(id_cards_enabled: false, member_photos_enabled: true)
      team = Repo.update!(team)
      member = CheckMemberPhoto.store(member, true, ~U[2026-12-30 18:04:05Z])
      %{team: team, member: member}
    end

    defp no_d4h, do: Req.Test.stub(App.Adapter.D4H, fn _conn -> flunk("D4H was called") end)

    defp counting_d4h(png) do
      test = self()

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        send(test, :d4h)
        Plug.Conn.send_resp(conn, 200, png)
      end)
    end

    defp copy!(member, version, bytes),
      do: :ok = member |> Member.photo_copy_key(version) |> FileStore.put(bytes)

    defp image(conn, team, member),
      do: get(conn, Web.MemberPhoto.path(team, member))

    test "answers from the copy at the member's time, with no D4H call (DW1)", ctx do
      copy!(ctx.member, Member.photo_version(ctx.member), "copy png")
      no_d4h()

      conn = image(ctx.conn, ctx.team, ctx.member)

      assert response(conn, 200) == "copy png"
      assert get_resp_header(conn, "content-type") == ["image/png"]
      assert get_resp_header(conn, "cache-control") == ["private, max-age=3600"]
    end

    test "a member with no photo is a 404, with no D4H call (DW2)", ctx do
      member = CheckMemberPhoto.store(ctx.member, false)
      no_d4h()

      assert ctx.conn |> image(ctx.team, member) |> response(404)
    end

    test "with no copy at the member's time, the first view fetches it once and copies it (DW3)",
         ctx do
      copy!(ctx.member, 5, "old copy")
      counting_d4h(png_fixture(640, 480))

      first = ctx.conn |> image(ctx.team, ctx.member) |> response(200)
      assert_received :d4h
      assert first |> Image.from_binary!() |> Image.width() == 480

      assert build_conn() |> log_in_user(ctx.user) |> image(ctx.team, ctx.member) |> response(200) ==
               first

      refute_received :d4h
    end

    test "a photo the check finds removed in the team's records is a 404 (DW7)", ctx do
      copy!(ctx.member, Member.photo_version(ctx.member), "copy png")

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        if conn.request_path =~ ~r{/documents$},
          do: Req.Test.json(conn, %{"results" => [], "totalSize" => 0}),
          else: flunk("D4H was asked for the image")
      end)

      CheckMemberPhoto.check_team(ctx.team, DateTime.utc_now())
      member = Repo.reload!(ctx.member)

      assert ctx.conn |> image(ctx.team, member) |> response(404)
    end

    test "a team with ID cards and Member photos off fetches from D4H each time (DW4)", ctx do
      team = ctx.team |> Ecto.Changeset.change(member_photos_enabled: false) |> Repo.update!()
      copy!(ctx.member, Member.photo_version(ctx.member), "copy png")
      counting_d4h(png_fixture(640, 480))

      assert ctx.conn |> image(team, ctx.member) |> response(200) != "copy png"
      assert_received :d4h
    end

    test "the original passes through from D4H and leaves no copy (DW4)", ctx do
      counting_d4h(png_fixture(640, 480))

      assert ctx.conn
             |> get(~p"/teams/#{ctx.team}/members/#{ctx.member.id}/image/original")
             |> response(200)

      assert_received :d4h
      assert FileStore.keys(:teams, ctx.team.id, :photo_copy) == {:ok, []}
    end
  end

  describe "for a member (#440)" do
    setup %{conn: conn} do
      %{team: team, user: user} = member_with_login_fixture()
      %{conn: log_in_user(conn, user), team: team, other: member_fixture(team)}
    end

    test "sends another member's photo, for their page's header",
         %{conn: conn, team: team, other: other} do
      Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 200, png_fixture(640, 480)))
      assert conn |> get(~p"/teams/#{team}/members/#{other.id}/image") |> response(200)
    end

    test "a certificate stays a 404: D4H marks them RESTRICTED",
         %{conn: conn, team: team, other: other} do
      award = certificate_award_fixture(team, other)

      assert_error_sent 404, fn ->
        get(conn, ~p"/teams/#{team}/members/#{other.id}/certificates/#{award.id}")
      end
    end
  end
end
