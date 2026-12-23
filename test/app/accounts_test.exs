defmodule App.AccountsTest do
  use App.DataCase

  import App.AccountsFixtures
  import App.DataFixtures

  alias App.Accounts
  alias App.Accounts.User
  alias App.Accounts.UserToken
  alias App.Model.Member
  alias App.Model.Team

  @now ~U[2026-10-04 12:00:00Z]

  describe "may_log_in?/2" do
    test "a current Owner or Editor on a team may, in any letter case" do
      team = team_fixture()
      manager_fixture(team, %{email: "owner@example.com"})
      manager_fixture(team, %{email: "editor@example.com", d4h_permission: 1})

      assert Accounts.may_log_in?("Owner@Example.com", @now)
      assert Accounts.may_log_in?("editor@example.com", @now)
    end

    test "members, retired managers, and managers who left may not" do
      team = team_fixture()
      manager_fixture(team, %{email: "member@example.com", d4h_permission: 2})
      manager_fixture(team, %{email: "retired@example.com", d4h_status: "RETIRED"})
      manager_fixture(team, %{email: "left@example.com", left_at: ~U[2026-01-01 00:00:00Z]})

      refute Accounts.may_log_in?("member@example.com", @now)
      refute Accounts.may_log_in?("retired@example.com", @now)
      refute Accounts.may_log_in?("left@example.com", @now)
      refute Accounts.may_log_in?("nobody@example.com", @now)
    end

    test "a bot D4H made an Owner may, even the team key's account" do
      team = team_fixture(%{d4h_access_key_member_id: 900, d4h_access_key_owner: "SAR Duty"})

      manager_fixture(team, %{
        email: "sarduty@example.com",
        d4h_member_id: 900,
        not_a_person: true
      })

      assert Accounts.may_log_in?("sarduty@example.com", @now)
    end

    test "only the manager rules make a team admin: no other email reaches a team (#1132)" do
      team = team_fixture()
      manager_fixture(team, %{email: "owner@example.com"})

      refute Accounts.may_log_in?("shared@example.com", @now)
      assert Team.get_managed_by("shared@example.com", @now) == []

      assert Accounts.may_log_in?("owner@example.com", @now)
      assert [%{id: id}] = Team.get_managed_by(" Owner@Example.com ", @now)
      assert id == team.id
    end

    test "an email D4H holds with a space around it still matches" do
      team = member_logins_team_fixture()
      manager_fixture(team, %{email: " owner@example.com "})
      member_fixture(team, %{email: "member@example.com ", d4h_permission: 2})

      assert [%{id: id}] = Team.get_managed_by("owner@example.com", @now)
      assert id == team.id
      assert [%Member{}] = Member.get_logins("member@example.com", @now)
      assert Member.current_email?("member@example.com", @now)
      assert %Member{} = Member.find_by_email(team, "member@example.com", @now)

      code = login_code_fixture("member@example.com")

      assert {:ok, %User{email: "member@example.com"}} =
               Accounts.log_in_with_code("member@example.com", code)
    end

    test "an organization admin's email may, with no D4H match (#512)" do
      organization = organization_fixture()
      organization_admin_fixture(organization, "office@wsara.example.org")

      assert Accounts.may_log_in?(" Office@WSARA.example.org ", @now)
      refute Accounts.may_log_in?("someone@wsara.example.org", @now)
    end

    test "a SAR Duty admin D4H doesn't list may not, even with an organization admin row" do
      organization = organization_fixture()
      organization_admin_fixture(organization, "gone@example.com")
      user_fixture(%{email: "gone@example.com", is_admin: true})

      refute Accounts.may_log_in?("gone@example.com", @now)
    end

    test "an admin who is a current member somewhere may, without managing a team" do
      team = team_fixture()
      manager_fixture(team, %{email: "admin@example.com", d4h_permission: 2})
      user_fixture(%{email: "admin@example.com", is_admin: true})

      assert Accounts.may_log_in?("admin@example.com", @now)
    end

    test "an admin D4H doesn't list, or lists as retired or left, may not" do
      team = team_fixture()
      manager_fixture(team, %{email: "retired@example.com", d4h_status: "RETIRED"})
      manager_fixture(team, %{email: "left@example.com", left_at: ~U[2026-01-01 00:00:00Z]})

      for email <- ["nobody@example.com", "retired@example.com", "left@example.com"] do
        user_fixture(%{email: email, is_admin: true})
        refute Accounts.may_log_in?(email, @now)
      end
    end
  end

  describe "member logins" do
    test "a current member of a team with member logins on may, in any letter case" do
      team = member_logins_team_fixture()
      member_fixture(team, %{email: "member@example.com", d4h_permission: 2})

      assert Accounts.may_log_in?("Member@Example.com", @now)
      assert [%{team: %Team{id: id}}] = Member.get_logins("member@example.com", @now)
      assert id == team.id
    end

    test "a member of a team with member logins off may not" do
      member_fixture(team_fixture(), %{email: "member@example.com", d4h_permission: 2})
      refute Accounts.may_log_in?("member@example.com", @now)
    end

    test "retired members and members who left may not" do
      team = member_logins_team_fixture()
      member_fixture(team, %{email: "retired@example.com", d4h_status: "RETIRED"})
      member_fixture(team, %{email: "left@example.com", left_at: ~U[2026-01-01 00:00:00Z]})

      refute Accounts.may_log_in?("retired@example.com", @now)
      refute Accounts.may_log_in?("left@example.com", @now)
    end

    test "a member marked not a person may, like a sign-in kiosk" do
      team = member_logins_team_fixture()
      kiosk = member_fixture(team, %{email: "kiosk@example.com", not_a_person: true})

      assert Accounts.may_log_in?("kiosk@example.com", @now)
      assert [%{id: id}] = Member.get_logins("kiosk@example.com", @now)
      assert id == kiosk.id
    end

    test "a member in their team's Retiring group may not (#514)" do
      team = member_logins_team_fixture()
      leavers = group_fixture(team)
      team |> Ecto.Changeset.change(retiring_d4h_group_id: leavers.d4h_group_id) |> Repo.update!()
      retiring = member_fixture(team, %{email: "retiring@example.com"})
      group_member_fixture(leavers, retiring)

      refute Accounts.may_log_in?("retiring@example.com", @now)
      assert Member.get_logins("retiring@example.com", @now) == []
    end

    test "a member with No access may not, and any other access level may" do
      team = member_logins_team_fixture()
      member_fixture(team, %{email: "none@example.com", d4h_permission: 4})

      refute Accounts.may_log_in?("none@example.com", @now)
      assert Member.get_logins("none@example.com", @now) == []

      for {permission, email} <- [
            {2, "member@example.com"},
            {3, "plus@example.com"},
            {nil, "unknown@example.com"}
          ] do
        member_fixture(team, %{email: email, d4h_permission: permission})
        assert Accounts.may_log_in?(email, @now)
      end
    end

    test "two members on one team with the same email match neither" do
      team = member_logins_team_fixture()
      member_fixture(team, %{email: "family@example.com"})
      member_fixture(team, %{email: "family@example.com"})

      refute Accounts.may_log_in?("family@example.com", @now)

      member_fixture(team, %{email: "pair@example.com"})
      member_fixture(team, %{email: "pair@example.com", d4h_permission: 4})

      refute Accounts.may_log_in?("pair@example.com", @now)
    end

    test "shares_email_query finds exactly the members a shared email keeps out" do
      team = member_logins_team_fixture()
      one = member_fixture(team, %{email: "family@example.com"})
      two = member_fixture(team, %{email: " Family@Example.com"})
      member_fixture(team, %{email: "left@example.com", d4h_status: "RETIRED"})
      member_fixture(team, %{email: "left@example.com"})
      for _ <- 1..2, do: member_fixture(team, %{email: nil})
      for _ <- 1..2, do: member_fixture(team, %{email: ""})
      member_fixture(member_logins_team_fixture(), %{email: "family@example.com"})

      ids = Member |> Member.shares_email_query(@now) |> Repo.all() |> Enum.map(& &1.id)
      assert Enum.sort(ids) == [one.id, two.id]
    end

    test "one person on two teams logs in as each, by team name" do
      north = member_logins_team_fixture(%{name: "North"})
      south = member_logins_team_fixture(%{name: "South"})
      member_fixture(south, %{email: "both@example.com"})
      member_fixture(north, %{email: "both@example.com"})

      assert ["North", "South"] =
               "both@example.com" |> Member.get_logins(@now) |> Enum.map(& &1.team.name)
    end

    test "a member gets an emailed code, and their number gets a texted one" do
      text_login_fixture()
      team = member_logins_team_fixture()
      member_fixture(team, %{email: "member@example.com", phone: "604-555-0199"})

      assert login_code_fixture("member@example.com") =~ ~r/^\d{8}$/
      assert text_code_fixture("+16045550199") =~ ~r/^\d{8}$/
    end
  end

  describe "Team.get_managed_by/2" do
    test "lists every team the email manages, by name" do
      north = team_fixture(%{name: "North SAR"})
      south = team_fixture(%{name: "South SAR"})
      other = team_fixture(%{name: "Other SAR"})
      manager_fixture(south, %{email: "sam@example.com"})
      manager_fixture(north, %{email: "sam@example.com", d4h_permission: 1})
      manager_fixture(other, %{email: "sam@example.com", d4h_permission: 2})

      managed = "sam@example.com" |> Team.get_managed_by(@now) |> Enum.map(& &1.id)
      assert managed == [north.id, south.id]
    end
  end

  describe "Retiring (#514)" do
    test "an Owner in their team's Retiring group manages it no longer" do
      team = team_fixture()
      leavers = group_fixture(team)
      other = group_fixture(team)
      team |> Ecto.Changeset.change(retiring_d4h_group_id: leavers.d4h_group_id) |> Repo.update!()
      retiring = manager_fixture(team, %{email: "retiring@example.com"})
      staying = manager_fixture(team, %{email: "staying@example.com"})
      group_member_fixture(leavers, retiring)
      group_member_fixture(other, staying)

      refute Accounts.may_log_in?("retiring@example.com", @now)
      assert Team.get_managed_by("retiring@example.com", @now) == []
      assert [%{id: id}] = Team.get_managed_by("staying@example.com", @now)
      assert id == team.id
      assert [%{email: "staying@example.com"}] = Member.get_managers(team, @now)
    end

    test "an Owner marked not a person still manages the team" do
      team = team_fixture()
      %{id: truck_id} = manager_fixture(team, %{email: "truck@example.com", not_a_person: true})

      assert [%{id: id}] = Team.get_managed_by("truck@example.com", @now)
      assert id == team.id
      assert [%{id: ^truck_id}] = Member.get_managers(team, @now)
    end

    test "another team's Retiring group with the same D4H id cuts nothing" do
      north = team_fixture()
      south = team_fixture()
      leavers = group_fixture(north)
      south_group = group_fixture(south, %{d4h_group_id: leavers.d4h_group_id})

      north
      |> Ecto.Changeset.change(retiring_d4h_group_id: leavers.d4h_group_id)
      |> Repo.update!()

      member = manager_fixture(south, %{email: "south@example.com"})
      group_member_fixture(south_group, member)

      assert [%{id: id}] = Team.get_managed_by("south@example.com", @now)
      assert id == south.id
    end
  end

  describe "login codes" do
    test "emails a manager an 8-digit code, and makes their user" do
      manager_fixture(team_fixture(), %{email: "pat@example.com"})

      code = deliver(" Pat@Example.com ")

      assert code =~ ~r/\A\d{8}\z/

      assert {:ok, %User{email: "pat@example.com"}} =
               Accounts.log_in_with_code("pat@example.com", code)
    end

    test "sends nothing, and makes no user, for an email that may not log in" do
      assert Accounts.deliver_login_code("stranger@example.com") == :ok
      refute Accounts.get_user_by_email("stranger@example.com")
      assert Repo.aggregate(UserToken, :count) == 0
    end

    test "a code works once, with spaces and in any email case" do
      %{user: user} = user_with_team_fixture()
      code = deliver(user.email)
      spaced = String.slice(code, 0, 4) <> " " <> String.slice(code, 4, 4)

      upcased = String.upcase(user.email)

      assert {:ok, %User{id: id}} = Accounts.log_in_with_code(upcased, spaced)
      assert id == user.id
      assert Accounts.log_in_with_code(user.email, code) == :error
    end

    test "a code expires after 15 minutes" do
      %{user: user} = user_with_team_fixture()
      code = deliver(user.email)
      sixteen_minutes_ago = DateTime.add(DateTime.utc_now(), -16, :minute)
      Repo.update_all(UserToken, set: [inserted_at: sixteen_minutes_ago])

      assert Accounts.log_in_with_code(user.email, code) == :error
    end

    test "a code dies after 5 wrong tries" do
      %{user: user} = user_with_team_fixture()
      code = deliver(user.email)
      wrong = if code == "00000000", do: "11111111", else: "00000000"

      for _ <- 1..5, do: assert(Accounts.log_in_with_code(user.email, wrong) == :error)

      assert Accounts.log_in_with_code(user.email, code) == :error
    end

    test "a code is no good for another email" do
      %{user: user} = user_with_team_fixture()
      %{user: other} = user_with_team_fixture()
      code = deliver(user.email)

      assert Accounts.log_in_with_code(other.email, code) == :error
      assert Accounts.log_in_with_code("nobody@example.com", code) == :error
    end

    test "a second request within a minute sends nothing more" do
      manager_fixture(team_fixture(), %{email: "twice@example.com"})

      :ok = Accounts.deliver_login_code("twice@example.com")
      :ok = Accounts.deliver_login_code("twice@example.com")

      assert_received {:email, _}
      refute_received {:email, _}
      assert Repo.aggregate(UserToken, :count) == 1
    end

    test "a second request within a minute sends a new code once 5 wrong tries killed the first" do
      %{user: user} = user_with_team_fixture()
      first = deliver(user.email)
      wrong = if first == "00000000", do: "11111111", else: "00000000"
      for _ <- 1..5, do: Accounts.log_in_with_code(user.email, wrong)

      assert {:ok, _user} = Accounts.log_in_with_code(user.email, deliver(user.email))
    end

    test "a later request replaces the code" do
      %{user: user} = user_with_team_fixture()
      first = deliver(user.email)

      Repo.update_all(UserToken,
        set: [inserted_at: DateTime.add(DateTime.utc_now(), -2, :minute)]
      )

      second = deliver(user.email)

      assert Repo.aggregate(UserToken, :count) == 1
      if first != second, do: assert(Accounts.log_in_with_code(user.email, first) == :error)
      assert {:ok, _} = Accounts.log_in_with_code(user.email, second)
    end

    test "the database keeps only the code's hash" do
      %{user: user} = user_with_team_fixture()
      code = deliver(user.email)

      refute Repo.one!(UserToken).token == code
    end

    test "the code is in the subject, the text, and the HTML, under the logo" do
      manager_fixture(team_fixture(), %{email: "html@example.com"})

      :ok = Accounts.deliver_login_code("html@example.com")

      assert_received {:email, email}
      [code, first, last] = Regex.run(~r/(\d{4}) (\d{4})/, email.subject)
      assert email.text_body =~ code
      assert email.html_body =~ ~s(monospace;">#{first}_#{last}</p>)

      assert email.html_body =~ ~s(<meta name="format-detection" content="telephone=no">)

      assert email.html_body =~
               ~s(/images/sarduty-logo-96.png" width="48" height="48" alt="SAR Duty")
    end

    test "the email ends with the domain line Safari reads, the code whole" do
      manager_fixture(team_fixture(), %{email: "otp@example.com"})

      :ok = Accounts.deliver_login_code("otp@example.com")

      assert_received {:email, email}
      [first, last] = Regex.run(~r/(\d{4}) (\d{4})/, email.subject, capture: :all_but_first)
      host = Web.Endpoint.host()
      assert email.text_body =~ ~r/@#{Regex.escape(host)} ##{first}#{last}\n\z/
      assert email.html_body =~ "@#{host} ##{first}#{last}"
    end

    test "the code works pasted with its underscore, typed with a dash, or spaces around it" do
      team = team_fixture()

      for {typed, i} <- Enum.with_index([&"#{&1}_#{&2}", &"#{&1}-#{&2}", &" #{&1}#{&2} "]) do
        email = "typed#{i}@example.com"
        manager_fixture(team, %{email: email})
        :ok = Accounts.deliver_login_code(email)
        assert_received {:email, sent}
        [first, last] = Regex.run(~r/(\d{4}) (\d{4})/, sent.subject, capture: :all_but_first)
        assert {:ok, _} = Accounts.log_in_with_code(email, typed.(first, last))
      end
    end
  end

  describe "text login codes" do
    test "are off without Twilio: nothing is texted and no code works" do
      manager_fixture(team_fixture(), %{email: "pat@example.com", phone: "604-555-1234"})

      refute Accounts.text_login?()
      assert Accounts.deliver_login_text("+16045551234") == :ok
      refute_received {:text, _, _}
      assert Repo.aggregate(UserToken, :count) == 0
      assert Accounts.log_in_with_text_code("+16045551234", "12345678") == :error
    end

    test "texts a manager at the number D4H has, however it's typed" do
      text_login_fixture()
      manager_fixture(team_fixture(), %{email: "pat@example.com", phone: "(604) 555-1234"})

      code = text_code_fixture("+16045551234")

      assert {:ok, %User{email: "pat@example.com"}} =
               Accounts.log_in_with_text_code("+16045551234", code)
    end

    test "the text has the code and the domain line phones read" do
      text_login_fixture()
      manager_fixture(team_fixture(), %{email: "pat@example.com", phone: "604-555-1234"})

      :ok = Accounts.deliver_login_text("+16045551234")

      assert_received {:text, "+16045551234", body}
      [first, last] = Regex.run(~r/code: (\d{4})-(\d{4})/, body, capture: :all_but_first)
      assert body =~ ~r/@\S+ ##{first}#{last}\z/
    end

    test "a refused text leaves no code, so the retry sends a new one at once" do
      text_login_fixture()
      manager_fixture(team_fixture(), %{email: "pat@example.com", phone: "604-555-1234"})

      Req.Test.stub(App.Adapter.Twilio, fn conn ->
        conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"code" => 20_500})
      end)

      assert Accounts.deliver_login_text("+16045551234") == {:error, {500, 20_500}}
      assert Repo.aggregate(UserToken, :count) == 0

      text_login_fixture()
      code = text_code_fixture("+16045551234")
      assert {:ok, %User{}} = Accounts.log_in_with_text_code("+16045551234", code)
    end

    test "sends nothing for a member who may not log in, or a number two people share" do
      text_login_fixture()
      team = team_fixture()

      manager_fixture(team, %{
        email: "member@example.com",
        phone: "604-555-0001",
        d4h_permission: 2
      })

      manager_fixture(team, %{email: "a@example.com", phone: "604-555-0002"})
      manager_fixture(team, %{email: "b@example.com", phone: "604 555 0002"})

      for phone <- ["+16045550001", "+16045550002", "+16045550003"] do
        assert Accounts.deliver_login_text(phone) == :ok
      end

      refute_received {:text, _, _}
      assert Repo.aggregate(UserToken, :count) == 0
    end

    test "one person listed on two teams with one number gets a code" do
      text_login_fixture()
      manager_fixture(team_fixture(), %{email: "pat@example.com", phone: "604-555-1234"})
      manager_fixture(team_fixture(), %{email: "Pat@Example.com", phone: "6045551234"})

      assert text_code_fixture("+16045551234") =~ ~r/\A\d{8}\z/
    end

    test "a texted code works only with the number, and an emailed one only with the email" do
      text_login_fixture()
      manager_fixture(team_fixture(), %{email: "pat@example.com", phone: "604-555-1234"})

      texted = text_code_fixture("+16045551234")
      assert Accounts.log_in_with_code("pat@example.com", texted) == :error

      Repo.delete_all(UserToken)
      emailed = deliver("pat@example.com")
      assert Accounts.log_in_with_text_code("+16045551234", emailed) == :error
    end

    test "a texted code dies after 5 wrong tries" do
      text_login_fixture()
      manager_fixture(team_fixture(), %{email: "pat@example.com", phone: "604-555-1234"})
      code = text_code_fixture("+16045551234")
      wrong = if code == "00000000", do: "11111111", else: "00000000"

      for _ <- 1..5, do: Accounts.log_in_with_text_code("+16045551234", wrong)

      assert Accounts.log_in_with_text_code("+16045551234", code) == :error
    end
  end

  describe "sessions" do
    test "a session token finds its user until deleted" do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)

      assert Accounts.get_user_by_session_token(token).id == user.id
      Accounts.delete_user_session_token(token)
      refute Accounts.get_user_by_session_token(token)
    end
  end

  # Sends a code through the test mailer and returns it.
  defp deliver(email) do
    :ok = Accounts.deliver_login_code(email)
    assert_received {:email, sent}
    [code] = Regex.run(~r/\d{4} \d{4}/, sent.subject)
    String.replace(code, " ", "")
  end
end
