defmodule Web.BadUrlTest do
  # Addresses a scanner sends: each is the sender's mistake, never a 500.
  use Web.ConnCase, async: true

  import App.AccountsFixtures
  import App.DataFixtures

  setup %{conn: conn} do
    %{conn: log_in_user(conn, user_fixture(%{is_admin: true})), team: team_fixture()}
  end

  test "an id too big for Postgres is not found", %{conn: conn, team: team} do
    for page <- ["members", "activities"] do
      assert_error_sent 404, fn ->
        get(conn, "/teams/#{team.subdomain}/#{page}/99999999999999999999")
      end
    end
  end

  test "a null character is a bad request", %{conn: conn, team: team} do
    assert_error_sent 400, fn -> get(conn, "/teams/#{team.subdomain}/members?q=a%00b") end
  end
end
