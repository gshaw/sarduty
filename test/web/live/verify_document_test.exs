defmodule Web.VerifyDocumentTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Adapter.D4H
  alias App.Model.PublishedPDF
  alias App.Repo

  # A published PDF's verify code opens the verify site's root (#970), beside the ID
  # card check: matched by host, with a client IP of its own per test.
  setup %{conn: conn} do
    team =
      %{name: "NSR", legal_name: "North Shore Rescue"}
      |> team_fixture()
      |> Ecto.Changeset.change(authorized_by_name: "Pat Lee", authorized_by_phone: "604-555-0100")
      |> Repo.update!()

    member = member_fixture(team, %{name: "Mercer, Nadia"})
    conn = conn |> Map.put(:host, Web.VerifyHost.host()) |> with_ip(unique_ip())
    %{conn: conn, team: team, member: member}
  end

  defp unique_ip, do: "10.2.#{System.unique_integer([:positive])}"
  defp with_ip(conn, ip), do: put_req_header(conn, "cf-connecting-ip", ip)

  defp letter(member, attrs \\ %{}) do
    attrs =
      Map.merge(%{year: 2025, primary_minutes: 212 * 60 + 30, secondary_minutes: 18 * 60}, attrs)

    tax_credit_letter_fixture(member, attrs)
  end

  defp path(pdf), do: ~p"/#{PublishedPDF.format_code(pdf.code)}"

  test "a typed ID shows what the document's verify page shows", %{conn: conn, member: member} do
    letter = letter(member)
    {:ok, lv, _html} = live(conn, ~p"/")

    typed = letter.code |> String.downcase()
    lv |> form("#check-form", check: %{code: typed}) |> render_submit()

    assert_patch(lv, path(letter))
    assert has_element?(lv, "#result-current", "Published by North Shore Rescue")
    # The definition and year, not the PDF's file title with SRVTC in it.
    assert has_element?(lv, "#result-title", "Tax credit letter, 2025")
    refute has_element?(lv, "#result-title", "SRVTC")
    assert has_element?(lv, "#result-team", "North Shore Rescue")
    assert has_element?(lv, "#result-shows", "Mercer, Nadia")
    assert has_element?(lv, "#result-shows", "212h 30m")
    assert has_element?(lv, "#result-shows", "230h 30m")
    assert has_element?(lv, "#result-contact", "604-555-0100")
  end

  test "the start page says how to check a document, and its printed link typed works",
       %{conn: conn, member: member} do
    letter = letter(member)
    {:ok, lv, _html} = live(conn, ~p"/")
    assert has_element?(lv, "#documents-note", "type the link printed under it")

    link = PublishedPDF.verify_link(letter.code)
    lv |> form("#check-form", check: %{code: link}) |> render_submit()
    assert_patch(lv, path(letter))
  end

  test "the verify code's link opens straight to the result", %{conn: conn, member: member} do
    letter = letter(member)
    {:ok, lv, _html} = live(conn, path(letter))
    assert has_element?(lv, "#result-current")

    # Scanned from the start page: the QR code holds the link in capitals.
    {:ok, lv, _html} = live(conn, ~p"/")
    link = letter.code |> PublishedPDF.verify_link() |> String.upcase()
    lv |> render_hook("scanned", %{"code" => link})
    assert_patch(lv, path(letter))
  end

  test "a letter's code from before #970 is not found, nor its old link (#970)",
       %{conn: conn, member: member} do
    letter(member, %{code: "SRVTC-K7Q4M2XA"})

    {:ok, lv, _html} = live(conn, "/SRVTC-K7Q4M2XA")
    assert has_element?(lv, "#result-not-found")

    # Its QR code's link, scanned from the start page.
    {:ok, lv, _html} = live(conn, ~p"/")

    lv
    |> render_hook("scanned", %{
      "code" => "https://#{Web.VerifyHost.host()}/letters/SRVTC-K7Q4M2XA"
    })

    assert has_element?(lv, "#result-not-found")
  end

  test "an unknown ID is not found", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/ZZZZZ-ZZZZZ-ZZZZZ")
    assert has_element?(lv, "#result-not-found", "No document has this code")
  end

  test "a replaced one says so and shows nothing from the PDF", %{conn: conn, member: member} do
    old = letter(member)

    {:ok, new} =
      PublishedPDF.publish(
        %{
          team_id: old.team_id,
          name: old.name,
          subject: old.subject,
          code: PublishedPDF.generate_code()
        },
        %{attachment: %{content: "%PDF new", title: "New", filename: "new.pdf"}},
        old.id
      )

    {:ok, lv, html} = live(conn, path(old))
    assert has_element?(lv, "#result-replaced", "Ask North Shore Rescue for the current one.")
    assert has_element?(lv, "#result-name", "Tax credit letter")
    refute html =~ "Mercer"

    {:ok, lv, _html} = live(conn, path(new))
    assert has_element?(lv, "#result-current")
  end

  test "a withdrawn one says who withdrew it, and shows nothing from the PDF",
       %{conn: conn, member: member} do
    letter = letter(member)

    letter
    |> Ecto.Changeset.change(withdrawn_at: ~U[2027-03-03 18:00:00.000000Z])
    |> Repo.update!()

    {:ok, lv, html} = live(conn, path(letter))

    assert has_element?(
             lv,
             "#result-withdrawn",
             "Withdrawn by North Shore Rescue on March 3, 2027."
           )

    refute html =~ "Mercer"
  end

  test "misses share the ID card check's limit", %{conn: conn, member: member} do
    letter = letter(member)

    for _ <- 1..20 do
      {:ok, _lv, _html} = live(conn, ~p"/ZZZZZ-ZZZZZ-ZZZZZ")
    end

    {:ok, lv, _html} = live(conn, path(letter))
    assert has_element?(lv, "#result-limited", "Wait a few minutes")
    refute has_element?(lv, "#result-current")
  end

  describe "a membership letter (#1260)" do
    setup %{team: team, member: member} do
      team =
        team
        |> membership_letters_fixture()
        |> set(d4h_refreshed_at: ~U[2026-10-20 19:50:00.000000Z])

      %{team: team, letter: membership_letter_fixture(team, member)}
    end

    defp set(record, changes), do: record |> Ecto.Changeset.change(changes) |> Repo.update!()

    defp open(conn, pdf) do
      {:ok, lv, _html} = live(conn, path(pdf))
      lv
    end

    defp text(lv, selector),
      do:
        lv
        |> element(selector)
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.text()
        |> squish()

    defp squish(text), do: text |> String.split() |> Enum.join(" ")

    test "says whether they are a member today, and names them as printed",
         %{conn: conn, team: team, member: member, letter: letter} do
      member = set(member, name: "Nadia Newname")

      lv = open(conn, letter)
      assert has_element?(lv, ".band-success", "Published by North Shore Rescue")
      assert text(lv, "#result-title") == "Membership letter"
      assert has_element?(lv, "#result-shows", "Mercer, Nadia")
      assert has_element?(lv, ".band-success #result-still-member", "Still a member today")
      published = Service.Format.date_long(letter.inserted_at, team.timezone)
      assert text(lv, "#result-shows") =~ ~r/Member as of ?#{published}$/

      assert text(lv, "#result-check") ==
               "Compare these with the paper. If they are not the same, contact the team."

      assert text(lv, "#result-records") ==
               "Membership today is from the team's D4H records, last refreshed Oct 20, 2026, 12:50."

      refute render(lv) =~ "Newname"

      group = group_fixture(team)
      team = set(team, retiring_d4h_group_id: group.d4h_group_id)
      group_member_fixture(group, member)

      lv = open(conn, letter)
      assert text(lv, ".band-warning") == "No longer a member"
      refute has_element?(lv, ".band-success")
      refute has_element?(lv, "#result-check")
      refute has_element?(lv, "#result-records")

      assert text(lv, "#result-former") ==
               "Mercer, Nadia is no longer a member. North Shore Rescue published this letter " <>
                 "on #{published}, and it was true that day. " <>
                 "This letter does not qualify for member benefits."

      refute render(lv) =~ "Newname"

      set(team, retiring_d4h_group_id: nil)
      member = set(member, left_at: ~U[2026-08-10 20:00:00Z])
      lv = open(conn, letter)
      assert text(lv, ".band-warning") == "No longer a member Retired Aug 2026"
      refute render(lv) =~ "Newname"

      set(member, left_at: nil)
      lv = open(conn, letter)
      assert has_element?(lv, "#result-still-member")
      refute render(lv) =~ "Newname"
    end

    test "stands after ID cards, member logins, and the switch go off",
         %{conn: conn, team: team, member: member, letter: letter} do
      set(team, id_cards_enabled: false, member_logins: false, membership_letters_enabled: false)
      assert conn |> open(letter) |> has_element?("#result-still-member")

      set(member, left_at: ~U[2026-08-10 20:00:00Z])
      assert conn |> open(letter) |> has_element?(".band-warning", "No longer a member")
    end

    test "Still a member today is on no other document, even a form of the same name",
         %{conn: conn, team: team, member: member} do
      form = form_fixture(team, %{name: "Membership letter"})

      {:ok, form_pdf} =
        PublishedPDF.publish(
          %{
            team_id: team.id,
            name: form.name,
            subject: "activity:1",
            code: PublishedPDF.generate_code(),
            form_id: form.id
          },
          %{
            attachment: %{content: "%PDF", title: "A form", filename: "form.pdf"},
            shows: [%{"label" => "Name", "text" => "Task 7"}]
          },
          nil
        )

      for pdf <- [form_pdf, letter(member)] do
        lv = open(conn, pdf)
        assert has_element?(lv, ".band-success")
        refute has_element?(lv, "#result-still-member")
        refute has_element?(lv, "#result-records")

        assert text(lv, "#result-check") ==
                 "Compare these with the paper. If they are not the same, contact the team."
      end
    end

    test "a team on SAR Duty Records names its records", %{conn: conn, team: team, letter: letter} do
      set(team, d4h_api_host: D4H.records_host())

      assert conn |> open(letter) |> text("#result-records") =~
               "Membership today is from SAR Duty Records, last refreshed Oct 20, 2026, 12:50."
    end

    test "a demo team's has the Sample band", %{conn: conn, team: team, letter: letter} do
      demo_team_fixture(team)
      lv = open(conn, letter)

      assert has_element?(lv, "#result-sample", "Sample")
      assert has_element?(lv, "#result-still-member")
    end

    test "scanning a former member's letter sounds like a problem",
         %{conn: conn, member: member, letter: letter} do
      set(member, left_at: ~U[2026-08-10 20:00:00Z])
      {:ok, lv, _html} = live(conn, ~p"/")
      lv |> form("#check-form", check: %{code: letter.code}) |> render_submit()

      assert_push_event(lv, "scan-sound", %{sound: :error})
    end
  end
end
