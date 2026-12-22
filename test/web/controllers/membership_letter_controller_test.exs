defmodule Web.MembershipLetterControllerTest do
  use Web.ConnCase

  import App.DataFixtures

  alias App.Model.PublishedPDF
  alias App.Repo

  # Another team's member and a member who isn't a team admin are in Web.TeamScopingTest.

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    %{conn: log_in_user(conn, user), user: user, team: signer_fixture(team)}
  end

  test "a team admin downloads a member's letter with the switch and member logins off",
       %{conn: conn, user: user, team: team} do
    refute team.member_logins or team.membership_letters_enabled
    member = member_fixture(team)
    conn = post(conn, ~p"/teams/#{team}/members/#{member}/membership-letter?tab=groups")

    assert "%PDF" <> _ = response(conn, 200)
    assert ["attachment; " <> _] = get_resp_header(conn, "content-disposition")
    assert [letter] = Repo.all(PublishedPDF)
    assert {letter.member_id, letter.user_id} == {member.id, user.id}
  end

  test "a retired member gets none, and the refusal shows on the tab it came from",
       %{conn: conn, team: team} do
    member = member_fixture(team, %{left_at: ~U[2026-08-10 20:00:00Z]})
    path = ~p"/teams/#{team}/members/#{member}/membership-letter"

    from_standing = post(conn, path <> "?tab=standing")
    assert redirected_to(from_standing) == ~p"/teams/#{team}/members/#{member}/standing"

    assert Phoenix.Flash.get(from_standing.assigns.flash, :error) ==
             "Only a current member can get a membership letter."

    for query <- ["?tab=attendance", "?tab=//example.com", ""],
        do:
          assert(redirected_to(post(conn, path <> query)) == ~p"/teams/#{team}/members/#{member}")

    assert Repo.aggregate(PublishedPDF, :count) == 0
  end
end
