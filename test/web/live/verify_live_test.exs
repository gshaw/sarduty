defmodule Web.VerifyLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.MemberCard
  alias App.Repo

  # The verify site is matched by host, like verify.sarduty.com in production. Each test
  # gets its own client IP, since the limit's counters outlive a test.
  setup %{conn: conn} do
    team = team_fixture()
    conn = conn |> Map.put(:host, Web.VerifyHost.host()) |> with_ip(unique_ip())
    %{conn: conn, team: team, member: member_fixture(team)}
  end

  defp unique_ip, do: "10.0.#{System.unique_integer([:positive])}"
  defp with_ip(conn, ip), do: put_req_header(conn, "fly-client-ip", ip)

  # A check by ?code=, which works from a result too, where the form isn't shown.
  defp check(lv, code), do: render_patch(lv, ~p"/?#{[code: code]}")

  test "anyone can open the page without logging in", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/")
    assert has_element?(lv, "#check-form")
    assert has_element?(lv, "#scanner")
    assert has_element?(lv, ~s(#sound-switch[role="switch"]))
    assert has_element?(lv, ~s(label[for="sound-switch"]), "Sound")
    assert has_element?(lv, "#verify-footer a", Web.Endpoint.host())
  end

  test "a typed code for a current member shows them as active", %{conn: conn, member: member} do
    card = member_card_fixture(member)
    {:ok, lv, _html} = live(conn, ~p"/")

    typed = card.code |> MemberCard.format_code() |> String.downcase()
    lv |> form("#check-form", check: %{code: typed}) |> render_submit()

    assert has_element?(lv, "#result-active")
    assert has_element?(lv, "#result-name", member.name)
    assert has_element?(lv, "#result-facts", "Active")
  end

  test "a scanned code is checked the same way", %{conn: conn, member: member} do
    card = member_card_fixture(member)
    {:ok, lv, _html} = live(conn, ~p"/")

    lv |> element("#scanner") |> render_hook("scanned", %{code: card.code})

    assert has_element?(lv, "#result-active")
  end

  test "after a scan, Verify another card opens the camera again", %{conn: conn, member: member} do
    card = member_card_fixture(member)
    {:ok, lv, _html} = live(conn, ~p"/")
    refute has_element?(lv, "#scanner[data-autostart]")

    lv |> element("#scanner") |> render_hook("scanned", %{code: card.code})
    assert has_element?(lv, ~s(#check-another[href="/?scan=1"]))

    {:ok, lv, _html} = live(conn, ~p"/?scan=1")
    assert has_element?(lv, "#scanner[data-autostart]")
  end

  test "after a typed code, Verify another card doesn't open the camera", %{
    conn: conn,
    member: member
  } do
    card = member_card_fixture(member)
    {:ok, lv, _html} = live(conn, ~p"/")

    lv |> form("#check-form", check: %{code: card.code}) |> render_submit()
    assert has_element?(lv, ~s(#check-another[href="/"]))
  end

  test "a card's QR link opens straight to the check", %{conn: conn, member: member} do
    card = member_card_fixture(member)

    path = card.code |> MemberCard.qr_url(Web.VerifyHost.url()) |> URI.parse() |> Map.get(:path)
    {:ok, lv, _html} = live(conn, path)

    assert has_element?(lv, "#result-active")
    assert has_element?(lv, "#result-photo")
    assert has_element?(lv, "#result-check", "address bar")
  end

  test "scanning a card's QR link on this page checks its code", %{conn: conn, member: member} do
    card = member_card_fixture(member)
    {:ok, lv, _html} = live(conn, ~p"/")

    link = MemberCard.qr_url(card.code, Web.VerifyHost.url())
    lv |> element("#scanner") |> render_hook("scanned", %{code: link})

    assert_patch(lv, ~p"/#{MemberCard.format_code(card.code)}")
    assert has_element?(lv, "#result-active")
  end

  test "scanning a link to another site flags the card", %{conn: conn, member: member} do
    card = member_card_fixture(member)
    {:ok, lv, _html} = live(conn, ~p"/")

    link = "https://sarduty-verify.com/verify/#{MemberCard.format_code(card.code)}"
    lv |> element("#scanner") |> render_hook("scanned", %{code: link})

    assert has_element?(lv, "#result-other-site", "sarduty-verify.com")
    refute has_element?(lv, "#result-active")
  end

  test "a member who left shows as not active", %{conn: conn, team: team} do
    member = member_fixture(team, %{left_at: ~U[2026-01-01 00:00:00Z]})
    card = member_card_fixture(member)

    {:ok, lv, _html} = live(conn, ~p"/?#{[code: card.code]}")

    assert has_element?(lv, "#result-inactive", "Retired Dec 2025")
    assert has_element?(lv, "#result-facts", "Not active")
    assert has_element?(lv, "#result-name", member.name)
    refute has_element?(lv, "#result-photo")
  end

  test "a retiring member shows as not active, with no photo and no date (#893)",
       %{conn: conn, team: team, member: member} do
    leavers = group_fixture(team)
    team |> Ecto.Changeset.change(retiring_d4h_group_id: leavers.d4h_group_id) |> Repo.update!()
    group_member_fixture(leavers, member)
    card = member_card_fixture(member)

    {:ok, lv, _html} = live(conn, ~p"/?#{[code: card.code]}")

    assert has_element?(lv, "#result-inactive", "Not an active member")
    refute has_element?(lv, "#result-inactive", "Retired")
    assert has_element?(lv, "#result-facts", "Not active")
    refute has_element?(lv, "#result-photo")
  end

  test "a cancelled card shows no member details", %{conn: conn, member: member} do
    card = member_card_fixture(member, %{revoked_at: DateTime.utc_now()})

    {:ok, lv, html} = live(conn, ~p"/?#{[code: card.code]}")

    assert has_element?(lv, "#result-revoked")
    refute html =~ member.name
  end

  test "an unknown or malformed code is not found", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/?#{[code: "AAAAA-AAAAA"]}")
    assert has_element?(lv, "#result-not-found")

    {:ok, lv, _html} = live(conn, ~p"/?#{[code: "not a code"]}")
    assert has_element?(lv, "#result-not-found")
  end

  test "a code that isn't valid UTF-8 shows the empty check page", %{conn: conn} do
    {:ok, lv, _html} = live(conn, "/%C0%AE")
    assert has_element?(lv, "#check-form")
    refute has_element?(lv, "#result-not-found")

    # Plug refuses a query string that isn't UTF-8 before the page sees it.
    assert_error_sent 400, fn -> get(conn, "/?code=%C0%AE") end
  end

  test "lists the qualifications the team shows on cards", %{
    conn: conn,
    team: team,
    member: member
  } do
    qualification = qualification_fixture(team)
    endorsement = endorsement_fixture(team, %{name: "First Aid", on_card: true})
    endorsement_qualification_fixture(endorsement, qualification)
    qualification_award_fixture(qualification, member)
    card = member_card_fixture(member)

    {:ok, lv, _html} = live(conn, ~p"/?#{[code: card.code]}")

    assert has_element?(lv, "#result-qualifications", "First Aid")
  end

  test "a scan or a typed code sounds its result, and an opened link doesn't", %{
    conn: conn,
    member: member
  } do
    card = member_card_fixture(member)
    {:ok, lv, _html} = live(conn, ~p"/")
    lv |> element("#scanner") |> render_hook("scanned", %{code: card.code})
    assert_push_event(lv, "scan-sound", %{sound: :ok})

    {:ok, lv, _html} = live(conn, ~p"/")
    lv |> element("#scanner") |> render_hook("scanned", %{code: "ZZZZZ-ZZZZZ"})
    assert_push_event(lv, "scan-sound", %{sound: :error})

    {:ok, lv, _html} = live(conn, ~p"/")
    lv |> form("#check-form", check: %{code: "ZZZZZ-ZZZZZ"}) |> render_submit()
    assert_push_event(lv, "scan-sound", %{sound: :error})

    {:ok, lv, _html} = live(conn, ~p"/")
    check(lv, card.code)
    refute_push_event(lv, "scan-sound", _payload)
  end

  test "the rest of the app isn't on the verify site", %{conn: conn} do
    assert conn |> get("/settings/team") |> redirected_to() ==
             Web.Endpoint.url() <> "/settings/team"

    # One segment reads as a code.
    {:ok, lv, _html} = live(conn, "/login")
    assert has_element?(lv, "#result-not-found")
    refute has_element?(lv, "#login_form")
  end

  describe "the limit on misses" do
    test "the 21st miss shows the limit and doesn't look the code up", %{
      conn: conn,
      member: member
    } do
      card = member_card_fixture(member)
      {:ok, lv, _html} = live(conn, ~p"/")

      for _ <- 1..20, do: check(lv, "ZZZZZ-ZZZZZ")
      assert has_element?(lv, "#result-not-found")

      check(lv, card.code)
      assert has_element?(lv, "#result-limited", "Wait a few minutes")
      refute has_element?(lv, "#result-active")
    end

    test "a limited IP doesn't stop others", %{conn: conn, member: member} do
      card = member_card_fixture(member)
      {:ok, lv, _html} = live(conn, ~p"/")
      for _ <- 1..21, do: check(lv, "ZZZZZ-ZZZZZ")
      assert has_element?(lv, "#result-limited")

      other = build_conn() |> Map.put(:host, conn.host) |> with_ip(unique_ip())
      {:ok, lv, _html} = live(other, ~p"/")

      check(lv, card.code)
      assert has_element?(lv, "#result-active")
    end

    test "real codes never count", %{conn: conn, member: member} do
      card = member_card_fixture(member)
      {:ok, lv, _html} = live(conn, ~p"/")

      for _ <- 1..25, do: check(lv, card.code)
      check(lv, "ZZZZZ-ZZZZZ")

      assert has_element?(lv, "#result-not-found")
    end

    test "input that can't be a code never counts", %{conn: conn, member: member} do
      card = member_card_fixture(member)
      {:ok, lv, _html} = live(conn, ~p"/")

      for _ <- 1..25, do: check(lv, "hello")
      check(lv, card.code)

      assert has_element?(lv, "#result-active")
    end

    test "a bad link opened directly counts", %{conn: conn} do
      for _ <- 1..10, do: {:ok, _lv, _html} = live(conn, ~p"/ZZZZZ-ZZZZZ")

      {:ok, lv, _html} = live(conn, ~p"/ZZZZZ-ZZZZZ")
      assert has_element?(lv, "#result-limited")
    end
  end

  # Coast Range SAR's sample cards (#854), in App.SampleRepo, seeded at boot.
  describe "sample cards" do
    test "the active sample shows Cameron as active, marked as a sample", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/SAMPX-ACTVX")

      assert has_element?(lv, "#result-sample", "never accept it as ID")
      assert has_element?(lv, "#result-active")
      assert has_element?(lv, "#result-name", "Cameron Ruiz")
      assert has_element?(lv, "#result-team", "Coast Range SAR")
      assert has_element?(lv, "#result-qualifications", "First aid")
      assert has_element?(lv, "#result-qualifications", "Ground search and rescue")
    end

    test "the retired and cancelled samples", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/SAMPX-RTRDX")
      assert has_element?(lv, "#result-sample")
      assert has_element?(lv, "#result-inactive")
      assert has_element?(lv, "#result-name", "Robin Tse")

      check(lv, "SAMPX-CNCDX")
      assert has_element?(lv, "#result-sample")
      assert has_element?(lv, "#result-revoked")
    end

    test "the not-found sample never counts toward the limit", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/")

      for _ <- 1..25, do: check(lv, "SAMPX-NCRDX")
      assert has_element?(lv, "#result-sample")
      assert has_element?(lv, "#result-not-found")

      check(lv, "ZZZZZ-ZZZZZ")
      assert has_element?(lv, "#result-not-found")
    end

    test "a real card's code never reads as a sample", %{conn: conn, member: member} do
      card = member_card_fixture(member)
      {:ok, lv, _html} = live(conn, ~p"/#{card.code}")

      assert has_element?(lv, "#result-active")
      refute has_element?(lv, "#result-sample")
    end

    test "the start page links to the samples", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/")
      assert lv |> element("#samples-link") |> render_click() |> follow_redirect(conn)
    end
  end

  describe "on the app's host" do
    setup %{conn: conn}, do: %{conn: %{conn | host: Web.Endpoint.host()}}

    test "there is no /verify (#153)", %{conn: conn} do
      assert conn |> get("/verify/K7Q4M-2XA9H") |> response(404)
      assert build_conn() |> get("/VERIFY/K7Q4M-2XA9H") |> response(404)
    end
  end

  describe "organizations" do
    test "a card from a member team keeps the team's brand, and names the organization",
         %{conn: conn} do
      team = team_fixture()
      organization = organization_fixture([team])
      card = member_card_fixture(member_fixture(team))

      {:ok, lv, _html} = live(conn, ~p"/#{MemberCard.format_code(card.code)}")

      assert has_element?(lv, "#result-organization", organization.name)
      refute has_element?(lv, "#result-organization a")
      refute has_element?(lv, "#verify-organization")
      assert has_element?(lv, "#check-another[href='/orgs/#{organization.slug}']")
    end

    test "a card from a team with no organization shows SAR Duty", %{conn: conn, member: member} do
      card = member_card_fixture(member)

      {:ok, lv, _html} = live(conn, ~p"/#{MemberCard.format_code(card.code)}")

      refute has_element?(lv, "#result-organization")
      refute has_element?(lv, "#verify-organization")
    end

    test "the organization's start page carries its brand", %{conn: conn} do
      organization = organization_fixture()

      {:ok, lv, _html} = live(conn, ~p"/orgs/#{organization.slug}")

      assert has_element?(lv, "#verify-footer-organization", organization.name)
      assert has_element?(lv, "#verify-organization img")
      assert has_element?(lv, "#check-form")
    end

    test "an unknown organization goes to the plain start page", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/orgs/nobody")
    end
  end
end
