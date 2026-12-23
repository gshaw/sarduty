defmodule Web.Org.OrgPagesTest do
  use Web.ConnCase

  import App.AccountsFixtures
  import Ecto.Query
  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Accounts.User
  alias App.Adapter.FileStore
  alias App.FileStoreOff
  alias App.Model.Event
  alias App.Model.Organization
  alias App.Model.OrganizationAdmin
  alias App.Repo

  # Dana is an organization admin of WSARA and a team admin of Coast Range, one of its
  # teams, as in #512's mockups.
  setup %{conn: conn} do
    %{user: dana, team: coast} = user_with_team_fixture(%{team: %{name: "Coast Range SAR"}})
    other_team = team_fixture(%{name: "Valley SAR"})

    organization =
      organization_fixture([coast, other_team], %{
        name: "Western SAR Association",
        short_name: "WSARA",
        slug: "wsara"
      })

    organization_admin_fixture(organization, dana.email)

    %{
      conn: conn,
      dana: dana,
      coast: coast,
      other_team: other_team,
      organization: organization
    }
  end

  @seen ~U[2026-11-01 12:00:00Z]

  defp events(kind), do: Event |> where([e], e.kind == ^kind) |> Repo.all()

  defp sar_duty_admin do
    admin = user_fixture(%{is_admin: true})
    # A SAR Duty admin logs in only while D4H lists them somewhere (#141).
    member_fixture(team_fixture(), %{email: admin.email, d4h_permission: 2})
    admin
  end

  describe "access" do
    test "an organization admin opens its pages", %{conn: conn, dana: dana} do
      conn = log_in_user(conn, dana)

      for path <- ~w(/orgs/wsara /orgs/wsara/settings /orgs/wsara/settings/admins
                     /orgs/wsara/settings/hours-tags /orgs/wsara/settings/fields) do
        assert {:ok, _lv, _html} = live(conn, path)
      end
    end

    test "an organization admin gets a 404 on another organization and its teams' pages",
         %{conn: conn, other_team: other_team} do
      organization_fixture([], %{slug: "nsara"})
      dana_only = user_fixture()
      organization = Repo.get_by!(Organization, slug: "wsara")
      organization_admin_fixture(organization, dana_only.email)
      conn = log_in_user(conn, dana_only)

      assert_error_sent 404, fn -> get(conn, ~p"/orgs/nsara") end
      assert_error_sent 404, fn -> get(conn, ~p"/orgs/missing") end
      assert_error_sent 404, fn -> get(conn, ~p"/teams/#{other_team}") end
    end

    test "a team admin of a member team gets a 404", %{conn: conn, other_team: other_team} do
      user = user_fixture()
      manager_fixture(other_team, %{email: user.email})

      assert_error_sent 404, fn -> conn |> log_in_user(user) |> get(~p"/orgs/wsara") end
    end

    test "a SAR Duty admin opens any organization's pages", %{conn: conn} do
      conn = log_in_user(conn, sar_duty_admin())
      assert {:ok, _lv, html} = live(conn, ~p"/orgs/wsara")
      assert html =~ "Coast Range SAR"
    end

    test "an organization admin with no team lands on the organization after logging in" do
      user = user_fixture()
      organization = Repo.get_by!(Organization, slug: "wsara")
      organization_admin_fixture(organization, user.email)

      assert Web.UserAuth.signed_in_path(user) == ~p"/orgs/wsara"
    end

    test "opening a page stamps their Last seen, not users.last_seen_at",
         %{conn: conn, dana: dana, organization: organization} do
      {:ok, _lv, _html} = conn |> log_in_user(dana) |> live(~p"/orgs/wsara")

      assert [%{last_seen_at: %DateTime{}}] = OrganizationAdmin.get_for_organization(organization)
      assert Repo.get!(User, dana.id).last_seen_at == nil
    end

    test "the switcher lists the organization", %{conn: conn, dana: dana, coast: coast} do
      {:ok, lv, _html} = conn |> log_in_user(dana) |> live(~p"/teams/#{coast}")
      assert has_element?(lv, "#switch-org-wsara", "Western SAR Association")
      assert has_element?(lv, "#switch-team-#{coast.subdomain}")
    end
  end

  describe "Teams" do
    test "lists its teams with counts and no people", %{conn: conn, dana: dana, coast: coast} do
      member_fixture(coast, %{name: "Wren Adams"})
      member_fixture(coast, %{name: "Bot", not_a_person: true})

      {:ok, lv, html} = conn |> log_in_user(dana) |> live(~p"/orgs/wsara")

      assert has_element?(lv, "#team-#{coast.id}-name", "Coast Range SAR")
      # Dana, and Wren; the bot is not a person.
      assert has_element?(lv, "#team-#{coast.id}-members", "2")
      assert has_element?(lv, "#team-#{coast.id}-refresh", "Never refreshed")
      refute html =~ "Wren Adams"
      refute has_element?(lv, "#search")
    end
  end

  describe "General" do
    test "an organization admin saves the name and time zone; the slug stays",
         %{conn: conn, dana: dana, organization: organization} do
      {:ok, lv, _html} = conn |> log_in_user(dana) |> live(~p"/orgs/wsara/settings")

      lv
      |> form("#organization-form",
        organization: %{name: "Western Search and Rescue", timezone: "America/Toronto"}
      )
      |> render_submit()

      saved = Repo.reload!(organization)
      assert saved.name == "Western Search and Rescue"
      assert saved.timezone == "America/Toronto"
      assert saved.slug == "wsara"
    end

    test "a new logo is sized for Wallet", %{conn: conn, dana: dana, organization: organization} do
      {:ok, lv, _html} = conn |> log_in_user(dana) |> live(~p"/orgs/wsara/settings")

      logo =
        file_input(lv, "#organization-form", :logo, [
          %{name: "logo.png", content: png_fixture(900, 300), type: "image/png"}
        ])

      render_upload(logo, "logo.png")
      lv |> form("#organization-form") |> render_submit()

      # In the file store (#1067), and logo_at moves the logo's URL on.
      saved = Repo.reload!(organization)
      assert DateTime.after?(saved.logo_at, organization.logo_at)
      assert {:ok, png} = saved |> Organization.logo_key() |> FileStore.get()
      assert {:ok, image} = Image.from_binary(png)
      assert Image.width(image) == 480
    end

    test "a logo the file store refuses saves nothing", %{conn: conn, dana: dana} do
      {:ok, lv, _html} = conn |> log_in_user(dana) |> live(~p"/orgs/wsara/settings")

      logo =
        file_input(lv, "#organization-form", :logo, [
          %{name: "logo.png", content: png_fixture(900, 300), type: "image/png"}
        ])

      render_upload(logo, "logo.png")
      FileStoreOff.turn_off()

      lv
      |> form("#organization-form", organization: %{name: "Renamed"})
      |> render_submit()

      assert has_element?(
               lv,
               ~s{.error-summary a[href="#organization-logo-file"]},
               "Logo not saved. Try again."
             )

      assert Repo.get_by!(Organization, slug: "wsara").name != "Renamed"
    end

    test "a form that fails keeps the old logo", %{
      conn: conn,
      dana: dana,
      organization: organization
    } do
      {:ok, before} = organization |> Organization.logo_key() |> FileStore.get()
      {:ok, lv, _html} = conn |> log_in_user(dana) |> live(~p"/orgs/wsara/settings")

      logo =
        file_input(lv, "#organization-form", :logo, [
          %{name: "logo.png", content: png_fixture(900, 300), type: "image/png"}
        ])

      render_upload(logo, "logo.png")
      lv |> form("#organization-form", organization: %{name: ""}) |> render_submit()

      assert Repo.reload!(organization).logo_at == organization.logo_at
      assert {:ok, ^before} = organization |> Organization.logo_key() |> FileStore.get()
    end

    test "a time zone not on the list is refused", %{conn: conn, dana: dana} do
      {:ok, lv, _html} = conn |> log_in_user(dana) |> live(~p"/orgs/wsara/settings")

      html = render_submit(lv, "save", %{organization: %{timezone: "Mars/Olympus"}})
      assert html =~ "Select a time zone."
    end
  end

  describe "Organization admins" do
    test "a SAR Duty admin adds and removes them", %{conn: conn, organization: organization} do
      {:ok, lv, _html} =
        conn |> log_in_user(sar_duty_admin()) |> live(~p"/orgs/wsara/settings/admins")

      lv
      |> form("#organization-admin-form",
        organization_admin: %{email: "Office@WSARA.example.org", reason: "Office"}
      )
      |> render_submit()

      added = Repo.get_by!(OrganizationAdmin, email: "office@wsara.example.org")
      assert has_element?(lv, "#organization-admin-#{added.id}", "office@wsara.example.org")

      lv |> element("#remove-organization-admin-#{added.id}") |> render_click()
      refute Repo.get(OrganizationAdmin, added.id)
      assert length(OrganizationAdmin.get_for_organization(organization)) == 1
    end

    test "an organization admin sees the list and SAR Duty admins, and can't change it",
         %{conn: conn, dana: dana, organization: organization} do
      sar_duty_admin = sar_duty_admin()
      [row] = OrganizationAdmin.get_for_organization(organization)
      {:ok, lv, _html} = conn |> log_in_user(dana) |> live(~p"/orgs/wsara/settings/admins")

      assert has_element?(lv, "#organization-admin-#{row.id}")
      assert has_element?(lv, "#sar-duty-admin-emails", sar_duty_admin.email)
      refute has_element?(lv, "#organization-admin-form")
      refute has_element?(lv, "#remove-organization-admin-#{row.id}")

      render_hook(lv, "add", %{organization_admin: %{email: "friend@example.org"}})
      render_hook(lv, "remove", %{id: row.id})

      assert [%{id: id}] = OrganizationAdmin.get_for_organization(organization)
      assert id == row.id
      assert events(:organization_admin_added) == []
    end
  end

  describe "Hours tags" do
    test "offers its teams' tags, counts them, and records the change",
         %{
           conn: conn,
           dana: dana,
           coast: coast,
           other_team: other_team,
           organization: organization
         } do
      tag_fixture(coast, "SRVTC Primary")
      tag_fixture(other_team, "SRVTC Primary")
      tag_fixture(coast, "Social")

      {:ok, lv, html} = conn |> log_in_user(dana) |> live(~p"/orgs/wsara/settings/hours-tags")
      assert html =~ "SRVTC Primary"

      html =
        lv
        |> form("#hours-tags-form", organization: %{primary_hours_tag: "SRVTC Primary"})
        |> render_change()

      assert html =~ "2 of 2 teams have this tag."

      lv
      |> form("#hours-tags-form", organization: %{primary_hours_tag: "SRVTC Primary"})
      |> render_submit()

      assert Repo.reload!(organization).primary_hours_tag == "SRVTC Primary"

      assert [event] = events(:organization_hours_tags_changed)

      assert event.user_id == dana.id
      assert event.data["after"]["primary"] == "SRVTC Primary"
    end

    test "a tag a team uses for other hours is refused, naming the team",
         %{conn: conn, dana: dana, coast: coast} do
      coast |> Ecto.Changeset.change(secondary_hours_tag: "Training") |> Repo.update!()
      tag_fixture(coast, "Training")

      {:ok, lv, _html} = conn |> log_in_user(dana) |> live(~p"/orgs/wsara/settings/hours-tags")

      html =
        lv
        |> form("#hours-tags-form", organization: %{primary_hours_tag: "Training"})
        |> render_submit()

      assert html =~ "Coast Range SAR uses Training for another kind of hours."
    end
  end

  describe "a team in the organization" do
    test "shows its totals and a refresh warning; organization admins get no Remove",
         %{conn: conn, dana: dana, coast: coast} do
      coast
      |> Ecto.Changeset.change(
        d4h_refresh_result: "Error: 500",
        d4h_refreshed_at: ~U[2026-10-01 18:00:00.000000Z]
      )
      |> Repo.update!()

      {:ok, lv, _html} = conn |> log_in_user(dana) |> live(~p"/orgs/wsara/teams/#{coast}")

      assert has_element?(lv, "#team-refresh-banner", "Not refreshed since Oct 1, 2026")
      assert has_element?(lv, "#team-members", "1 member")
      refute has_element?(lv, "#remove-team")

      render_click(lv, "remove", %{})
      assert Repo.reload!(coast).organization_id != nil
    end

    test "a team not in the organization is a 404", %{conn: conn, dana: dana} do
      outside = team_fixture()

      assert_error_sent 404, fn ->
        conn |> log_in_user(dana) |> get(~p"/orgs/wsara/teams/#{outside}")
      end
    end

    test "a SAR Duty admin removes it", %{conn: conn, coast: coast} do
      {:ok, lv, _html} =
        conn |> log_in_user(sar_duty_admin()) |> live(~p"/orgs/wsara/teams/#{coast}")

      {:ok, _lv, html} =
        lv
        |> element("#remove-team", "Remove team")
        |> render_click()
        |> follow_redirect(conn |> log_in_user(sar_duty_admin()))

      assert html =~ "Removed Coast Range SAR from WSARA."
      assert Repo.reload!(coast).organization_id == nil
    end
  end

  describe "ID cards on a team's page" do
    test "an organization admin turns them off, and its team admins get an email",
         %{conn: conn, dana: dana, coast: coast} do
      dana |> Ecto.Changeset.change(last_seen_at: @seen) |> Repo.update!()
      coast |> member_fixture() |> member_card_fixture()
      {:ok, lv, _html} = conn |> log_in_user(dana) |> live(~p"/orgs/wsara/teams/#{coast}")

      assert has_element?(lv, "#team-id-cards-state", "1 card")
      lv |> element("#id-cards-off") |> render_click()

      assert has_element?(lv, "#team-id-cards-state", "Off")
      refute Repo.reload!(coast).id_cards_enabled
      assert_received {:email, %{subject: "ID cards are off for Coast Range SAR"}}

      lv |> element("#id-cards-on") |> render_click()
      assert Repo.reload!(coast).id_cards_enabled
    end

    test "a SAR Duty admin's confirms name who gets the email (#1128)",
         %{conn: conn, coast: coast} do
      seen_admins(coast)
      for _n <- 1..25, do: coast |> member_fixture() |> member_card_fixture()
      admin = sar_duty_admin()
      {:ok, lv, _html} = conn |> log_in_user(admin) |> live(~p"/orgs/wsara/teams/#{coast}")

      off = attributes(lv, "#id-cards-off")

      assert off["data-confirm"] ==
               "Turn off ID cards for Coast Range SAR? This cancels its 25 ID cards. Emails Alex Chen and Avery Chen, its team admins who use SAR Duty."

      assert off["data-confirm-check"] == "I understand 25 ID cards stop working."

      assert attributes(lv, "#remove-team")["data-confirm"] ==
               "Remove Coast Range SAR from WSARA? Emails Alex Chen and Avery Chen, its team admins who use SAR Duty."

      # Sam logs in while the dialog is open: the confirm didn't name them, so no email.
      User
      |> Repo.get_by!(email: "sam@example.com")
      |> Ecto.Changeset.change(last_seen_at: @seen)
      |> Repo.update!()

      lv |> element("#id-cards-off") |> render_click()

      assert_received {:email, %{to: [{"", "alex@example.com"}]}}
      assert_received {:email, %{to: [{"", "avery@example.com"}]}}
      refute_received {:email, _email}

      assert attributes(lv, "#id-cards-on")["data-confirm"] ==
               "Turn on ID cards for Coast Range SAR? Members add their card from Your membership. Emails Alex Chen, Avery Chen, and Sam Lee, its team admins who use SAR Duty."
    end

    test "an organization admin's confirms count, and the page names nobody",
         %{conn: conn, dana: dana, coast: coast} do
      seen_admins(coast)
      {:ok, lv, html} = conn |> log_in_user(dana) |> live(~p"/orgs/wsara/teams/#{coast}")

      assert attributes(lv, "#id-cards-off")["data-confirm"] ==
               "Turn off ID cards for Coast Range SAR? This cancels its 0 ID cards. Emails 2 team admins who use SAR Duty."

      lv |> element("#id-cards-off") |> render_click()

      assert attributes(lv, "#id-cards-on")["data-confirm"] =~
               "Emails 2 team admins who use SAR Duty."

      for text <- ["Alex Chen", "Avery Chen", "alex@example.com", "avery@example.com"] do
        refute html =~ text
        refute render(lv) =~ text
      end
    end
  end

  defp seen_admins(team) do
    for {name, email, seen} <- [
          {"Alex Chen", "alex@example.com", @seen},
          {"Avery Chen", "avery@example.com", @seen},
          {"Sam Lee", "sam@example.com", nil}
        ] do
      manager_fixture(team, %{name: name, email: email})
      user_fixture(%{email: email, last_seen_at: seen})
    end
  end

  defp attributes(lv, selector) do
    [{_tag, attributes, _children}] =
      lv |> element(selector) |> render() |> Floki.parse_fragment!()

    Map.new(attributes)
  end

  describe "the Teams stat switch" do
    test "a view with no teams says so, in place of the table", %{
      conn: conn,
      dana: dana,
      coast: coast,
      other_team: other_team
    } do
      for team <- [coast, other_team],
          do: team |> Ecto.Changeset.change(d4h_refresh_result: "OK") |> Repo.update!()

      conn = log_in_user(conn, dana)

      for {view, title} <- [
            {"not-refreshing", "Every team is refreshing"},
            {"id-cards-off", "Every team has ID cards on"},
            {"untagged", "No untagged activities"}
          ] do
        {:ok, lv, _html} = live(conn, ~p"/orgs/wsara?view=#{view}")
        assert has_element?(lv, "#no-matching-teams", title)
        refute has_element?(lv, "#teams")
      end
    end

    test "each count matches the rows its view shows", %{conn: conn, dana: dana, coast: coast} do
      coast
      |> Ecto.Changeset.change(id_cards_enabled: false, d4h_refresh_result: "OK")
      |> Repo.update!()

      conn = log_in_user(conn, dana)

      {:ok, lv, _html} = live(conn, ~p"/orgs/wsara")
      assert has_element?(lv, "#team-view-all", "2")
      assert has_element?(lv, "#team-view-not-refreshing", "1")
      assert has_element?(lv, "#team-view-id-cards-off", "1")

      {:ok, lv, _html} = live(conn, ~p"/orgs/wsara?view=id-cards-off")
      assert has_element?(lv, "#team-#{coast.id}")

      assert lv
             |> element("#teams")
             |> render()
             |> Floki.parse_fragment!()
             |> Floki.find("tr")
             |> length() == 1

      {:ok, lv, _html} = live(conn, ~p"/orgs/wsara?view=not-refreshing")
      refute has_element?(lv, "#team-#{coast.id}")
    end

    test "an unknown view falls back to All", %{conn: conn, dana: dana} do
      {:ok, lv, _html} = conn |> log_in_user(dana) |> live(~p"/orgs/wsara?view=nonsense")
      assert has_element?(lv, "#team-view-all[aria-current=page]")
    end
  end

  describe "Add a team" do
    test "is a 404 for an organization admin", %{conn: conn, dana: dana} do
      conn = log_in_user(conn, dana)
      assert_error_sent 404, fn -> get(conn, ~p"/orgs/wsara/teams/new") end
      {:ok, lv, _html} = live(conn, ~p"/orgs/wsara")
      refute has_element?(lv, "#add-team")
    end

    test "offers only teams in no organization, and adds one",
         %{conn: conn, organization: organization} do
      free = team_fixture(%{name: "Ridge SAR"})
      taken = team_fixture(%{name: "Taken SAR"})
      organization_fixture([taken])
      conn = log_in_user(conn, sar_duty_admin())

      {:ok, lv, html} = live(conn, ~p"/orgs/wsara/teams/new")
      assert has_element?(lv, ~s|#add-team-cancel[href="#{~p"/orgs/wsara"}"]|)
      assert html =~ "Ridge SAR"
      refute html =~ "Taken SAR"
      refute html =~ "Coast Range SAR"

      lv |> form("#add-team-form", team: %{team_id: free.id}) |> render_submit()
      lv |> element("#add-team-dialog") |> render_hook("add_confirmed", %{})
      assert_redirect(lv, ~p"/orgs/wsara/teams/#{free}")
      assert Repo.reload!(free).organization_id == organization.id
    end

    test "asks first, saying nobody gets an email when no team admin has logged in (#1128)",
         %{conn: conn, organization: organization} do
      free = team_fixture(%{name: "Ridge SAR"})
      manager_fixture(free, %{email: "ridge@example.com"})
      user = user_fixture(%{email: "ridge@example.com"})
      {:ok, lv, _html} = conn |> log_in_user(sar_duty_admin()) |> live(~p"/orgs/wsara/teams/new")
      refute has_element?(lv, "#add-team-changes", "email")

      lv |> form("#add-team-form", team: %{team_id: free.id}) |> render_submit()

      assert has_element?(lv, "#add-team-dialog-question", "Add Ridge SAR to WSARA?")

      assert has_element?(
               lv,
               "#add-team-dialog",
               "Its ID cards name Western SAR Association. Nobody gets an email: none of its team admins has logged in to SAR Duty yet."
             )

      assert Repo.reload!(free).organization_id == nil

      lv |> element("#add-team-dialog") |> render_hook("add_cancelled", %{})
      refute has_element?(lv, "#add-team-dialog")
      assert Repo.reload!(free).organization_id == nil

      lv |> form("#add-team-form", team: %{team_id: free.id}) |> render_submit()
      # They log in while it's open; the dialog said nobody, so nobody gets one.
      user |> Ecto.Changeset.change(last_seen_at: @seen) |> Repo.update!()
      lv |> element("#add-team-dialog") |> render_hook("add_confirmed", %{})

      assert_redirect(lv, ~p"/orgs/wsara/teams/#{free}")
      assert Repo.reload!(free).organization_id == organization.id
      refute_received {:email, _email}
    end

    test "a clashing organization tag saved before Add team shows the error, not the dialog",
         %{conn: conn, organization: organization} do
      free =
        %{name: "Ridge SAR"}
        |> team_fixture()
        |> Ecto.Changeset.change(secondary_hours_tag: "WSARA")
        |> Repo.update!()

      {:ok, lv, _html} = conn |> log_in_user(sar_duty_admin()) |> live(~p"/orgs/wsara/teams/new")

      organization |> Ecto.Changeset.change(primary_hours_tag: "WSARA") |> Repo.update!()
      html = lv |> form("#add-team-form", team: %{team_id: free.id}) |> render_submit()

      assert html =~ "Ridge SAR&#39;s own tag for secondary hours repeats one of WSARA&#39;s."
      refute has_element?(lv, "#add-team-dialog")
    end

    test "a clashing hours tag saved while it asks adds nothing", %{
      conn: conn,
      organization: organization
    } do
      organization |> Ecto.Changeset.change(primary_hours_tag: "WSARA") |> Repo.update!()
      free = team_fixture(%{name: "Ridge SAR"})
      {:ok, lv, _html} = conn |> log_in_user(sar_duty_admin()) |> live(~p"/orgs/wsara/teams/new")

      lv |> form("#add-team-form", team: %{team_id: free.id}) |> render_submit()

      assert has_element?(
               lv,
               "#add-team-dialog",
               "its tax credit letters count WSARA's hours tags"
             )

      free |> Ecto.Changeset.change(secondary_hours_tag: "WSARA") |> Repo.update!()
      html = lv |> element("#add-team-dialog") |> render_hook("add_confirmed", %{})

      assert html =~ "Ridge SAR&#39;s own tag for secondary hours repeats one of WSARA&#39;s."
      refute has_element?(lv, "#add-team-dialog")
      assert Repo.reload!(free).organization_id == nil
    end

    test "a crafted id for a team in another organization is refused", %{conn: conn} do
      taken = team_fixture()
      other = organization_fixture([taken])
      {:ok, lv, _html} = conn |> log_in_user(sar_duty_admin()) |> live(~p"/orgs/wsara/teams/new")

      html = render_submit(lv, "add", %{team: %{team_id: taken.id}})

      assert html =~ "Select a team in no organization."
      assert Repo.reload!(taken).organization_id == other.id
    end
  end

  describe "team settings" do
    test "names the organization and who to reach", %{conn: conn, dana: dana, coast: coast} do
      sar_duty_admin = sar_duty_admin()
      conn = log_in_user(conn, dana)

      {:ok, lv, _html} = live(conn, ~p"/teams/#{coast}/settings")
      assert has_element?(lv, "#settings-organization", "Western SAR Association")

      {:ok, lv, _html} = live(conn, ~p"/teams/#{coast}/settings/admins")
      assert has_element?(lv, "#organization-admin-emails", dana.email)
      assert has_element?(lv, "#sar-duty-admin-emails", sar_duty_admin.email)
    end
  end

  # Every org page, from the router, as an organization admin, with members' names,
  # emails, and phones seeded: none of them shows. A new org page joins with no change
  # here.
  describe "no people" do
    test "no org page shows a member's name, email, phone, or member field value",
         %{conn: conn, dana: dana, coast: coast, other_team: other_team} do
      # A restricted member field of the organization's: SAR Duty keeps its values for
      # team admins (#1056), and the organization never sees one.
      people =
        for team <- [coast, other_team] do
          birth =
            custom_field_fixture(team, %{
              target: "member",
              title: "Year of birth",
              restricted: true,
              owner_type: "Organisation",
              owner_id: 7
            })

          member_fixture(team, %{
            name: "Quill Ostrander",
            email: "quill@example.com",
            phone: "604-555-0199",
            custom_values: %{"#{birth.d4h_custom_field_id}" => "Born 1931"}
          })
        end

      form = form_fixture(Repo.get_by!(Organization, slug: "wsara"))
      field = custom_field_fixture(coast, %{owner_type: "Organisation", owner_id: 7})

      paths =
        for %{path: "/orgs/:slug" <> _rest = path, plug: Phoenix.LiveView.Plug} <-
              Web.Router.__routes__() do
          id = if path =~ "/fields/", do: field.id, else: form.id

          path
          |> String.replace(":slug", "wsara")
          |> String.replace(":subdomain", coast.subdomain)
          |> String.replace(":id", to_string(id))
        end

      assert "/orgs/wsara" in paths

      # As an organization admin, and as a SAR Duty admin, who also opens Add a team.
      for user <- [dana, sar_duty_admin()], path <- paths, person <- people do
        html = page_html(log_in_user(conn, user), path)

        for value <- [person.name, person.email, person.phone, "Born 1931"], html do
          refute html =~ value, "#{path} shows #{value}"
        end
      end
    end
  end

  describe "Fields (#872)" do
    alias App.Adapter.D4H
    alias App.Model.CustomField
    alias App.Operation.RefreshD4HData.UpsertCustomFields

    defp agency(options),
      do: %D4H.CustomField{
        d4h_custom_field_id: 5,
        target: "incident",
        title: "Agency",
        field_type: "single_choice",
        owner_type: "Organisation",
        owner_id: 7,
        options: options
      }

    defp option(id, label, owner_type, owner_id),
      do: %{
        "id" => id,
        "label" => label,
        "ordering" => id,
        "archived" => false,
        "owner_type" => owner_type,
        "owner_id" => owner_id
      }

    test "lists the organization's fields once, and names the team that added a choice",
         %{conn: conn, dana: dana, coast: coast, other_team: other_team} do
      now = DateTime.utc_now()
      police = option(1, "Police", "Organisation", 7)

      own = %D4H.CustomField{
        d4h_custom_field_id: 9,
        target: "incident",
        title: "Team notes",
        field_type: "text",
        owner_type: "Team",
        owner_id: coast.d4h_team_id
      }

      UpsertCustomFields.save(coast.id, [], [agency([police]), own], now)

      UpsertCustomFields.save(
        other_team.id,
        [],
        [agency([police, option(2, "Coast Guard", "Team", other_team.d4h_team_id)])],
        now
      )

      conn = log_in_user(conn, dana)
      {:ok, lv, _html} = live(conn, ~p"/orgs/wsara/settings/fields")

      [field] =
        coast.id |> CustomField.get_all("incident") |> Enum.filter(&(&1.title == "Agency"))

      assert has_element?(lv, "#fields-kind-incident[aria-current]", "1")

      assert has_element?(
               lv,
               "#field-#{field.id} a[href='/orgs/wsara/settings/fields/#{field.id}']"
             )

      refute render(lv) =~ "Team notes"

      {:ok, lv, _html} = live(conn, ~p"/orgs/wsara/settings/fields/#{field.id}")
      assert has_element?(lv, "#field-choices li", "Police")
      assert has_element?(lv, "#field-details", "Valley SAR added")
      assert has_element?(lv, "#field-details li", "Coast Guard")
    end

    test "a safety report's field has no page and no kind (#841)",
         %{conn: conn, dana: dana, coast: coast} do
      report_field =
        custom_field_fixture(coast, %{
          title: "Form 7 sent",
          target: "safety_report",
          owner_type: "Organisation",
          owner_id: 7
        })

      conn = log_in_user(conn, dana)
      {:ok, lv, _html} = live(conn, ~p"/orgs/wsara/settings/fields")
      refute has_element?(lv, "#fields-kind-safety_report")
      refute render(lv) =~ "Form 7 sent"

      assert_raise Ecto.NoResultsError, fn ->
        live(conn, ~p"/orgs/wsara/settings/fields/#{report_field.id}")
      end
    end

    test "a team's own field is not the organization's", %{conn: conn, dana: dana, coast: coast} do
      own = custom_field_fixture(coast, %{title: "Team notes", owner_type: "Team"})

      assert_raise Ecto.NoResultsError, fn ->
        conn |> log_in_user(dana) |> live(~p"/orgs/wsara/settings/fields/#{own.id}")
      end
    end
  end

  # nil for a page this user gets a 404 on.
  defp page_html(conn, path) do
    case live(conn, path) do
      {:ok, _lv, html} -> html
      {:error, {_kind, %{to: to}}} -> flunk("#{path} redirected to #{to}")
    end
  rescue
    Web.Status.NotFound -> nil
  end
end
