defmodule Web.Settings.TeamLogoLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Adapter.FileStore
  alias App.FileStoreOff
  alias App.Model.ChangeSetRow
  alias App.Model.Team
  alias App.RecordsStub
  alias App.Repo

  defp upload(lv, name, content, type) do
    lv
    |> file_input("#logo-form", :logo, [%{name: name, content: content, type: type}])
    |> render_upload(name)
  end

  describe "on a Records team" do
    setup %{conn: conn} do
      %{user: user, team: team} = records_team_with_user_fixture(%{d4h_access_key: "sdr_key"})
      remove_stored_logo_on_exit(team)
      %{conn: log_in_user(conn, user), team: team}
    end

    test "Change logo is in General's Actions", %{conn: conn, team: team} do
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/settings")

      assert has_element?(
               lv,
               ~s|#team-logo-change[href="/teams/#{team.subdomain}/settings/logo"]|
             )
    end

    test "a logo goes to Records as a PNG up to 1024 px, and SAR Duty keeps a copy at once",
         %{conn: conn, team: team} do
      RecordsStub.stub(fn _method, _path, _body -> {200, %{"id" => 5}} end)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/settings/logo")
      assert has_element?(lv, "#team-logo-none")
      upload(lv, "logo.png", png_fixture(2000, 1000), "image/png")

      {:ok, _page, html} = lv |> form("#logo-form") |> render_submit() |> follow_redirect(conn)
      assert html =~ "Logo saved."

      path = "/teams/#{team.d4h_team_id}/image"
      assert_received {:records, "PUT", ^path, {:bytes, <<0x89, "PNG", _rest::binary>> = png}}
      image = Image.from_binary!(png)
      assert {Image.width(image), Image.height(image)} == {1024, 512}

      [row] = Repo.all(ChangeSetRow)
      assert {row.action, row.status} == {:set_team_logo, :applied}
      assert team |> Team.logo_key() |> FileStore.get() == {:ok, png}
      assert Repo.reload!(team).logo_at
    end

    test "Remove logo deletes it in Records and here", %{conn: conn, team: team} do
      RecordsStub.stub(fn _method, _path, _body -> {200, %{}} end)
      team = team_logo_fixture(team, png_fixture(40, 40))
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/settings/logo")

      assert has_element?(
               lv,
               ~s|#download-logo[href="/teams/#{team.subdomain}/settings/logo/original"]|
             )

      {:ok, _page, html} =
        lv |> element("#remove-logo") |> render_click() |> follow_redirect(conn)

      assert html =~ "Logo removed."
      path = "/teams/#{team.d4h_team_id}/image"
      assert_received {:records, "DELETE", ^path, nil}
      refute team |> Repo.reload!() |> Team.has_logo?()
      assert team |> Team.logo_key() |> FileStore.get() == {:error, :not_found}
    end

    test "says so when the store doesn't take the copy", %{conn: conn, team: team} do
      RecordsStub.stub(fn _method, _path, _body -> {200, %{"id" => 5}} end)
      FileStoreOff.use_s3()
      Req.Test.stub(FileStore, &Plug.Conn.send_resp(&1, 403, ""))
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/settings/logo")
      upload(lv, "logo.png", png_fixture(40, 30), "image/png")

      lv |> form("#logo-form") |> render_submit()

      assert has_element?(lv, "#flash-error", "It shows after the nightly refresh.")
      refute Repo.reload!(team).logo_at
    end

    test "shows the saved logo on blue, a checkerboard, and white, not a picked file",
         %{conn: conn, team: team} do
      team = team_logo_fixture(team, png_fixture(40, 40))
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/settings/logo")
      saved = Web.TeamController.logo_url(team, :fit)

      for kind <- ~w(blue checks white) do
        assert has_element?(lv, ~s|#logo-swatch-#{kind} #logo-#{kind}[src="#{saved}"]|)
      end

      upload(lv, "logo.png", png_fixture(40, 30), "image/png")

      for kind <- ~w(blue checks white) do
        assert has_element?(lv, ~s|#logo-#{kind}[src="#{saved}"]|)
      end
    end

    test "a file that isn't an image says so, and nothing is sent", %{conn: conn, team: team} do
      RecordsStub.stub(fn _method, _path, _body -> {200, %{}} end)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/settings/logo")
      upload(lv, "logo.png", "not an image", "image/png")

      lv |> form("#logo-form") |> render_submit()
      assert has_element?(lv, "#flash-error", "SAR Duty cannot read this logo.")
      refute_received {:records, _method, _path, _body}
    end

    test "Download original logo sends the saved file", %{conn: conn, team: team} do
      png = png_fixture(40, 40)
      team_logo_fixture(team, png)

      conn = get(conn, ~p"/teams/#{team}/settings/logo/original")
      assert response(conn, 200) == png
      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "attachment"
    end
  end

  describe "on a D4H team" do
    setup %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture(%{team: %{d4h_access_key: "d4h_key"}})
      remove_stored_logo_on_exit(team)
      %{conn: log_in_user(conn, user), team: team}
    end

    test "a logo goes to D4H as the team's profile document, and the old one goes",
         %{conn: conn, team: team} do
      RecordsStub.stub(fn _method, _path, _body -> {200, %{"id" => 99}} end, %{
        "/documents" => [%{"id" => 11}]
      })

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/settings/logo")
      upload(lv, "logo.png", png_fixture(40, 30), "image/png")

      {:ok, _page, html} = lv |> form("#logo-form") |> render_submit() |> follow_redirect(conn)
      assert html =~ "Logo saved."

      assert_received {:records, "POST", "/documents", {:multipart, form}}
      assert form =~ ~s(name="targetResourceType"\r\n\r\nTeam)
      assert form =~ ~s(name="targetResourceId"\r\n\r\n#{team.d4h_team_id})
      assert form =~ ~s(name="profile"\r\n\r\ntrue)
      assert_received {:records, "DELETE", "/documents/11", nil}
    end

    test "D4H's refusal shows in the toast, and no copy is saved", %{conn: conn, team: team} do
      RecordsStub.stub(fn _method, _path, _body -> {403, %{"title" => "Forbidden"}} end)
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/settings/logo")
      upload(lv, "logo.png", png_fixture(40, 30), "image/png")

      assert lv |> form("#logo-form") |> render_submit() =~ "D4H refused it"
      refute team |> Repo.reload!() |> Team.has_logo?()
    end
  end
end
