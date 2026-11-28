defmodule App.Mailer.TeamAdminMailerTest do
  use App.DataCase

  import App.AccountsFixtures
  import App.DataFixtures

  alias App.Mailer.TeamAdminMailer
  alias App.Model.TeamLoginGrant

  @seen ~U[2026-11-01 12:00:00Z]

  defp seen(email), do: user_fixture(%{email: email, last_seen_at: @seen})

  test "only team admins in good standing whose login has been seen, A to Z by name" do
    team = team_fixture()
    leavers = group_fixture(team)
    team |> Ecto.Changeset.change(retiring_d4h_group_id: leavers.d4h_group_id) |> Repo.update!()

    manager_fixture(team, %{name: "Zoe Owner", email: "zoe@example.com"})
    seen("zoe@example.com")
    manager_fixture(team, %{name: "Eli Editor", email: "eli@example.com", d4h_permission: 1})
    user_fixture(%{email: "eli@example.com"})
    member_fixture(team, %{name: "Avery Grant", email: "avery@example.com"})
    TeamLoginGrant.grant!(team, "avery@example.com", "Treasurer")
    seen("avery@example.com")
    TeamLoginGrant.grant!(team, "office@example.com", "Office")
    group_member_fixture(leavers, manager_fixture(team, %{email: "retiring@example.com"}))
    seen("retiring@example.com")

    assert TeamAdminMailer.recipients(team, DateTime.utc_now()) == [
             %{name: "Avery Grant", email: "avery@example.com"},
             %{name: "Zoe Owner", email: "zoe@example.com"}
           ]
  end

  test "a grant with no member is named by its email; one email in two cases is one recipient" do
    team = team_fixture()
    manager_fixture(team, %{name: "Riley Owner", email: "Riley@example.com"})
    manager_fixture(team, %{name: "ash Editor", email: "riley@example.com", d4h_permission: 1})
    seen("riley@example.com")
    TeamLoginGrant.grant!(team, "office@example.com", "Office")
    seen("office@example.com")

    assert TeamAdminMailer.recipients(team, DateTime.utc_now()) == [
             %{name: "ash Editor", email: "riley@example.com"},
             %{name: "office@example.com", email: "office@example.com"}
           ]
  end

  test "a SAR Duty admin who is a team admin counts, though their visits are never stamped" do
    team = team_fixture()
    manager_fixture(team, %{name: "Kim Owner", email: "kim@example.com"})

    kim = user_fixture(%{email: "Kim@example.com"})
    kim |> Ecto.Changeset.change(is_admin: true) |> Repo.update!()

    manager_fixture(team, %{name: "Lee Owner", email: "lee@example.com"})
    user_fixture(%{email: "lee@example.com"})

    assert TeamAdminMailer.recipients(team, DateTime.utc_now()) == [
             %{name: "Kim Owner", email: "kim@example.com"}
           ]
  end

  test "sends only to the confirmed emails still on the list" do
    team = team_fixture(%{name: "Coast Range SAR"})
    manager_fixture(team, %{email: "seen@example.com"})
    seen("seen@example.com")
    manager_fixture(team, %{email: "later@example.com"})
    seen("later@example.com")

    TeamAdminMailer.deliver_id_cards(
      team,
      true,
      "admin@example.com",
      0,
      ["seen@example.com", "gone@example.com"],
      DateTime.utc_now()
    )

    assert_received {:email, %{to: [{"", "seen@example.com"}]}}
    refute_received {:email, _email}
  end
end
