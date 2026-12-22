defmodule Web.MeControllerTest do
  use Web.ConnCase

  import App.DataFixtures

  alias App.Model.PublishedPDF
  alias App.Repo

  describe "membership_letter/2" do
    setup %{conn: conn} do
      %{team: team, member: member, user: user} = member_with_login_fixture()
      team = membership_letters_fixture(team)
      %{conn: log_in_user(conn, user), team: team, member: member, user: user}
    end

    defp get_letter(conn, team), do: post(conn, ~p"/teams/#{team}/me/membership-letter")

    test "publishes the letter once, and goes to its PDF, which opens in the browser",
         %{conn: conn, team: team, member: member, user: user} do
      path = conn |> get_letter(team) |> redirected_to()
      opened = get(conn, path)

      assert "%PDF" <> _ = response(opened, 200)
      assert ["application/pdf" <> _] = get_resp_header(opened, "content-type")

      assert [~s(inline; filename="Membership_letter) <> _] =
               get_resp_header(opened, "content-disposition")

      assert conn |> get_letter(team) |> redirected_to() == path
      assert [%PublishedPDF{} = letter] = Repo.all(PublishedPDF)
      assert {letter.member_id, letter.user_id} == {member.id, user.id}
    end

    test "the switch off or a member who is not a person publishes nothing and says why",
         %{conn: conn, team: team, member: member} do
      me = ~p"/teams/#{team}/me"
      not_a_person = member |> Ecto.Changeset.change(not_a_person: true) |> Repo.update!()
      refused = get_letter(conn, team)

      assert redirected_to(refused) == me
      assert flash(refused) == "Only a current member can get a membership letter."

      not_a_person |> Ecto.Changeset.change(not_a_person: false) |> Repo.update!()
      team |> Ecto.Changeset.change(membership_letters_enabled: false) |> Repo.update!()
      refused = get_letter(conn, team)

      assert redirected_to(refused) == me
      assert flash(refused) == "Your team has membership letters turned off."
      assert Repo.aggregate(PublishedPDF, :count) == 0
    end

    test "a team admin viewing as the member publishes nothing",
         %{team: team, member: member} do
      admin = App.AccountsFixtures.user_fixture()
      manager_fixture(team, %{email: admin.email})

      refused =
        build_conn()
        |> log_in_user(admin)
        |> post(~p"/teams/#{team}/members/#{member}/view-as")
        |> get_letter(team)

      assert redirected_to(refused) == ~p"/teams/#{team}/me"
      assert flash(refused) == "You're viewing as #{member.name}, so nothing is saved."
      assert Repo.aggregate(PublishedPDF, :count) == 0
    end

    defp flash(conn), do: Phoenix.Flash.get(conn.assigns.flash, :error)
  end
end
