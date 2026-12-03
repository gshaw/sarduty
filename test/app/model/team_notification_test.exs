defmodule App.Model.TeamNotificationTest do
  use App.DataCase

  import App.DataFixtures

  alias App.Mailer.TeamAdminMailer
  alias App.Model.Member
  alias App.Model.TeamNotification

  defp admin(id, name, email), do: %Member{id: id, name: name, email: email}

  describe "recipients/4" do
    setup do
      %{
        alex: admin(1, "Alex Chen", "alex@example.com"),
        morgan: admin(2, "Morgan Ellis", "morgan@example.com"),
        sam: admin(3, "Sam Rivera", "sam@example.com")
      }
    end

    test "nothing saved, or Nobody, gives nobody", %{alex: alex} do
      for kind <- [:get_help, :certificates, :chores], who <- [nil, :nobody] do
        assert TeamNotification.recipients(kind, who, [alex.id], [alex]) == []
      end
    end

    test "every gives every team admin, also for Get help", c do
      for kind <- [:get_help, :chores] do
        assert TeamNotification.recipients(kind, :every, [], [c.alex, c.morgan, c.sam]) ==
                 [c.alex, c.morgan, c.sam]
      end
    end

    test "picked gives only the picks still team admins", c do
      assert TeamNotification.recipients(:chores, :picked, [c.morgan.id, 99], [c.alex, c.morgan]) ==
               [c.morgan]
    end

    test "picked with none left gives every team admin for certificates and chores, nobody for Get help",
         c do
      team_admins = [c.alex, c.sam]

      for kind <- [:certificates, :chores],
          do: assert(TeamNotification.recipients(kind, :picked, [99], team_admins) == team_admins)

      assert TeamNotification.recipients(:get_help, :picked, [99], team_admins) == []
    end

    test "two who share an email get one, the first A to Z", c do
      twin = admin(4, "Blake Chen", " ALEX@example.com")
      team_admins = [twin, c.alex, c.morgan]

      assert TeamNotification.recipients(:chores, :every, [], team_admins) ==
               [%{twin | email: "ALEX@example.com"}, c.morgan]

      assert TeamNotification.recipients(:chores, :picked, [c.alex.id, twin.id], team_admins)
             |> Enum.map(& &1.id) == [twin.id]
    end
  end

  describe "shown/4" do
    test "picked, every, picks all gone, and nobody" do
      alex = admin(1, "Alex Chen", "alex@example.com")
      sam = admin(2, "Sam Rivera", "sam@example.com")

      assert TeamNotification.shown(:chores, :picked, [2], [alex, sam]) == {:picked, [sam]}
      assert TeamNotification.shown(:chores, :every, [], [alex, sam]) == {:every, [alex, sam]}
      assert TeamNotification.shown(:chores, :picked, [9], [alex, sam]) == {:every, [alex, sam]}
      assert TeamNotification.shown(:get_help, :picked, [9], [alex, sam]) == :nobody
      assert TeamNotification.shown(:chores, nil, [], [alex, sam]) == :nobody
      assert TeamNotification.shown(:chores, :picked, [9], []) == {:every, []}
    end
  end

  describe "Member.get_notified_managers/2, every team admin" do
    test "only team admins who have logged in and have an email, not retiring" do
      team = team_fixture()
      now = DateTime.utc_now()
      seen = DateTime.utc_now(:second)

      kept = logged_in_manager_fixture(team, %{name: "Alex Chen", email: "alex@example.com"})
      manager_fixture(team, %{name: "Never Logged", email: "never@example.com"})
      manager_fixture(team, %{name: "No Email", email: nil})

      not_admin = member_fixture(team, %{name: "Not Admin", d4h_permission: 2})
      App.AccountsFixtures.user_fixture(%{email: not_admin.email, last_seen_at: seen})

      retiring = logged_in_manager_fixture(team, %{name: "Retiring Riley"})
      group = group_fixture(team)
      group_member_fixture(group, retiring)
      team |> Ecto.Changeset.change(retiring_d4h_group_id: group.d4h_group_id) |> Repo.update!()

      site_admin = manager_fixture(team, %{name: "Site Admin", email: "jordan@example.com"})
      App.AccountsFixtures.user_fixture(%{email: site_admin.email, is_admin: true})

      twin = manager_fixture(team, %{name: "Blake Chen", email: "Alex@Example.com "})

      assert team |> Member.get_notified_managers(now) |> Enum.map(& &1.id) ==
               [kept.id, twin.id, site_admin.id]

      assert TeamNotification.recipients(
               :chores,
               :every,
               [],
               Member.get_notified_managers(team, now)
             )
             |> Enum.map(& &1.id) == [kept.id, site_admin.id]
    end

    test "on a Try a demo team every team admin counts as logged in, for notifications only" do
      team = team_fixture()
      demo_team_fixture(team)
      alex = manager_fixture(team, %{name: "Alex Chen"})
      now = DateTime.utc_now()

      assert team |> Member.get_notified_managers(now) |> Enum.map(& &1.id) == [alex.id]
      assert TeamAdminMailer.recipients(team, now) == []
    end
  end
end
