defmodule Web.ChangeHistoryLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.D4HChange
  alias App.Model.MemberStandingChange
  alias App.Model.PublishedPDF
  alias App.Operation.AddAwayPeriod
  alias App.Operation.GetMembershipLetter
  alias App.Repo

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    member = member_fixture(team, %{name: "Jane Doe"})
    activity = activity_fixture(team, %{title: "Rope rescue"})

    D4HChange.insert!(%D4HChange{
      team_id: team.id,
      member_id: member.id,
      activity_id: activity.id,
      record_kind: :attendance,
      action: :changed,
      fields: ["status"],
      old_value: %{"status" => "absent"},
      new_value: %{"status" => "attending"},
      seen_after: ~U[2026-10-09 17:00:00.000000Z],
      seen_at: ~U[2026-10-09 17:10:00.000000Z]
    })

    %{conn: log_in_user(conn, user), team: team, member: member, activity: activity}
  end

  test "a member's history shows what changed in D4H", ctx do
    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members/#{ctx.member.id}/history")

    assert has_element?(lv, "#member-history", "Rope rescue attendance changed: attended")
    assert has_element?(lv, "#member-history", "Oct 9, 10:00 to 10:10")
    assert has_element?(lv, "#member-history", "Someone outside SAR Duty")
  end

  test "an away period the sync added says SAR Duty added it", ctx do
    now = DateTime.utc_now()
    left_at = DateTime.add(now, -120, :day)
    {:ok, _period} = AddAwayPeriod.rejoined(ctx.team, ctx.member, left_at, nil, now)
    %MemberStandingChange{id: id} = Repo.one!(MemberStandingChange)

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{ctx.team}/members/#{ctx.member.id}/history")

    row = "#member-history-standing-#{id}"
    assert has_element?(lv, row, "Away period added: Retired")
    assert lv |> element("#{row} td:last-child") |> render() =~ ~r{>\s*SAR Duty\s*<}
  end

  test "an activity's history names the member", ctx do
    {:ok, lv, _html} =
      live(ctx.conn, ~p"/teams/#{ctx.team}/activities/#{ctx.activity.id}/history")

    assert has_element?(lv, "#activity-history", "Jane Doe attendance changed: attended")
  end

  test "a membership letter a member got shows once, however often they got it (#1260)", ctx do
    team = membership_letters_fixture(ctx.team)
    user = App.AccountsFixtures.user_fixture()
    now = DateTime.utc_now()

    {:ok, letter} = GetMembershipLetter.call(team, ctx.member, :member, user, now)
    {:ok, _same} = GetMembershipLetter.call(team, ctx.member, :member, user, now)

    {:ok, lv, _html} = live(ctx.conn, ~p"/teams/#{team}/members/#{ctx.member.id}/history")

    code = PublishedPDF.format_code(letter.code)
    assert has_element?(lv, "#member-history", "Published Membership letter, #{code}")
    assert has_element?(lv, "#member-history", user.email)
    assert [_before, _after] = lv |> render() |> String.split("Published Membership letter")
  end
end
