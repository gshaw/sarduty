defmodule Web.MemberCardControllerTest do
  use Web.ConnCase

  import App.DataFixtures

  # Card images are on the verify site, matched by host. Each test gets its own IP, since
  # misses count against it.
  setup %{conn: conn} do
    team = team_fixture(%{d4h_access_key: "team-key"})
    %{member: member_fixture(team), verify: verify_conn(conn)}
  end

  defp verify_conn(conn) do
    conn
    |> Map.put(:host, Web.VerifyHost.host())
    |> put_req_header("cf-connecting-ip", "10.2.#{System.unique_integer([:positive])}")
  end

  test "sends the member's D4H photo for a valid card", %{verify: conn, member: member} do
    card = member_card_fixture(member)

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      assert conn.request_path =~ "/members/#{member.d4h_member_id}/image"
      Plug.Conn.send_resp(conn, 200, png_fixture(640, 480))
    end)

    conn = get(conn, ~p"/#{card.code}/photo")

    assert image_size(response(conn, 200)) == {480, 480}
  end

  test "the active sample card gets the placeholder, without asking D4H (#854)", %{verify: conn} do
    {width, height} = conn |> get(~p"/SAMPX-ACTVX/photo") |> response(200) |> image_size()
    assert width == height

    assert build_conn() |> verify_conn() |> get(~p"/SAMPX-RTRDX/photo") |> response(404)
  end

  test "sends a square placeholder when D4H's photo won't decode", %{verify: conn, member: member} do
    card = member_card_fixture(member)
    Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 200, "not an image"))

    conn = get(conn, ~p"/#{card.code}/photo")

    {width, height} = image_size(response(conn, 200))
    assert width == height
  end

  test "sends the photo in the Google pass banner", %{verify: conn, member: member} do
    card = member_card_fixture(member)
    Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 200, png_fixture(640, 480)))

    conn = get(conn, ~p"/#{card.code}/banner")

    assert image_size(response(conn, 200)) == {1032, 336}
  end

  test "the banner 404s for a cancelled card", %{verify: conn, member: member} do
    card = member_card_fixture(member, %{revoked_at: DateTime.utc_now()})
    assert conn |> get(~p"/#{card.code}/banner") |> response(404)
  end

  test "sends the placeholder when D4H has no photo", %{verify: conn, member: member} do
    card = member_card_fixture(member)
    Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 404, ""))

    conn = get(conn, ~p"/#{card.code}/photo")

    assert response(conn, 200)
  end

  test "404s for a member who left the team, without calling D4H", %{verify: conn} do
    team = team_fixture(%{d4h_access_key: "team-key"})
    card = member_card_fixture(member_fixture(team, %{left_at: ~U[2026-01-01 00:00:00Z]}))

    assert conn |> get(~p"/#{card.code}/photo") |> response(404)
    assert conn |> get(~p"/#{card.code}/banner") |> response(404)
  end

  test "404s for a cancelled card without calling D4H", %{verify: conn, member: member} do
    card = member_card_fixture(member, %{revoked_at: DateTime.utc_now()})

    conn = get(conn, ~p"/#{card.code}/photo")

    assert response(conn, 404)
  end

  describe "the verify limit" do
    setup %{verify: conn} do
      ip = "10.1.#{System.unique_integer([:positive])}"
      %{verify: put_req_header(conn, "cf-connecting-ip", ip)}
    end

    test "photo 404s count, and a limited IP is refused", %{verify: conn, member: member} do
      card = member_card_fixture(member)
      Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 200, png_fixture(64, 64)))

      for _ <- 1..20, do: assert(conn |> get(~p"/ZZZZZZZZZZ/photo") |> response(404))

      assert conn |> get(~p"/#{card.code}/photo") |> response(429)
      assert build_conn() |> verify_conn() |> get(~p"/#{card.code}/photo") |> response(200)
    end

    test "banner 404s count too", %{verify: conn, member: member} do
      card = member_card_fixture(member)

      for _ <- 1..20, do: assert(conn |> get(~p"/ZZZZZZZZZZ/banner") |> response(404))

      assert conn |> get(~p"/#{card.code}/banner") |> response(429)
    end
  end

  test "the main site has no card images", %{member: member} do
    card = member_card_fixture(member)

    for path <- ["/verify/#{card.code}/photo", "/verify/#{card.code}/banner"] do
      assert build_conn() |> get(path) |> response(404)
    end
  end

  defp image_size(png) do
    image = Image.from_binary!(png)
    {Image.width(image), Image.height(image)}
  end
end
