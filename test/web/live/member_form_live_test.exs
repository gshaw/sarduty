defmodule Web.MemberFormLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.ChangeSet
  alias App.Model.ChangeSetRow
  alias App.Model.Member
  alias App.RecordsStub
  alias App.Repo

  setup %{conn: conn} do
    %{user: user, team: team} = records_team_with_user_fixture(%{d4h_access_key: "sdr_key"})
    admin = Repo.get_by!(Member, team_id: team.id, email: user.email)
    %{conn: log_in_user(conn, user), team: team, admin: admin}
  end

  defp stub_ok,
    do: RecordsStub.stub(fn _method, _path, _body -> {200, RecordsStub.member_json(77)} end)

  test "a team admin adds a member through Records", %{conn: conn, team: team} do
    stub_ok()
    {:ok, list, _html} = live(conn, ~p"/teams/#{team}/members")
    assert has_element?(list, "#member-add")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/new")
    assert has_element?(lv, ~s|#member-cancel[href="#{~p"/teams/#{team}/members"}"]|)

    {:ok, _lv, html} =
      lv
      |> form("#member-form",
        form: %{name: "Casey New", email: "Casey@Example.com", joined_on: "2026-01-15"}
      )
      |> render_submit()
      |> follow_redirect(conn)

    assert html =~ "Saved Casey New."

    assert_received {:records, "POST", "/members", body}
    assert body["name"] == "Casey New"
    assert body["email"] == "casey@example.com"
    assert body["permission"] == 2
    # The day, as D4H keeps it (#1058).
    assert body["startsAt"] == "2026-01-15T00:00:00Z"

    change_set = Repo.get_by!(ChangeSet, team_id: team.id, source: :edit)

    assert [%ChangeSetRow{action: :create_member, status: :applied, d4h_record_id: 77}] =
             Repo.preload(change_set, :rows).rows
  end

  test "an email another member has is refused, naming them", %{conn: conn, team: team} do
    stub_ok()
    avery = member_fixture(team, %{name: "Avery Chen", email: "Avery@Example.com"})
    member = member_fixture(team, %{name: "Sam Rivera"})
    error = "Avery Chen has this email. Enter one no other member uses."

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/new")

    lv
    |> form("#member-form",
      form: %{name: "Casey New", email: " avery@example.com", joined_on: "2026-01-15"}
    )
    |> render_submit()

    assert has_element?(lv, "#member-form .error-summary", error)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/edit")
    lv |> form("#member-form", form: %{email: "avery@example.com"}) |> render_submit()
    assert has_element?(lv, "#member-form .error-summary", error)
    refute_received {:records, _method, _path, _body}

    # Someone who left doesn't hold their email back.
    avery |> Ecto.Changeset.change(d4h_status: "RETIRED") |> Repo.update!()
    lv |> form("#member-form", form: %{email: "avery@example.com"}) |> render_submit()
    assert_received {:records, "PATCH", _path, %{"email" => "avery@example.com"}}
  end

  test "a member who shares an email already can have another detail changed",
       %{conn: conn, team: team} do
    stub_ok()
    [member, _other] = for _ <- 1..2, do: member_fixture(team, %{email: "pair@example.com"})

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/edit")
    lv |> form("#member-form", form: %{position: "Rope lead"}) |> render_submit()

    assert_received {:records, "PATCH", _path, %{"position" => "Rope lead"}}
  end

  test "the only team admin cannot stop being one", %{conn: conn, team: team, admin: admin} do
    stub_ok()
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{admin.id}/edit")

    html = lv |> form("#member-form", form: %{team_admin: "false"}) |> render_submit()
    assert html =~ "Make another member a team admin first."

    refute_received {:records, _method, _path, _body}
  end

  test "a change sends only what changed, and retiring is on Standing (#1053)",
       %{conn: conn, team: team, admin: admin} do
    stub_ok()
    manager_fixture(team)

    {:ok, page, _html} = live(conn, ~p"/teams/#{team}/members/#{admin.id}")
    assert has_element?(page, "#member-actions #member-edit")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{admin.id}/edit")
    assert has_element?(lv, ~s|#member-cancel[href="#{~p"/teams/#{team}/members/#{admin.id}"}"]|)
    lv |> form("#member-form", form: %{position: "Training Officer"}) |> render_submit()

    path = "/members/#{admin.d4h_member_id}"
    assert_received {:records, "PATCH", ^path, %{"position" => "Training Officer"} = body}
    assert map_size(body) == 1

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{admin.id}/edit")
    refute has_element?(lv, "#member-retire")
  end

  test "Records' refusal shows as the error", %{conn: conn, team: team} do
    RecordsStub.stub(fn _method, _path, _body -> {400, %{"title" => "Enter a shorter name."}} end)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/new")

    html =
      lv
      |> form("#member-form", form: %{name: "Casey New", joined_on: "2026-01-15"})
      |> render_submit()

    assert html =~ "Enter a shorter name."
  end

  test "Change member has no photo: Change photo is its own page (#1028)",
       %{conn: conn, team: team, admin: admin} do
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{admin.id}/edit")
    refute has_element?(lv, "#member-photo")
  end

  test "a name is needed, and the error summary lists it", %{conn: conn, team: team} do
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/new")
    lv |> form("#member-form", form: %{name: "", joined_on: ""}) |> render_submit()

    assert has_element?(lv, "#member-form .error-summary", "Enter the member's name.")
  end

  test "another team's member 404s", %{conn: conn, team: team} do
    other = member_fixture(team_fixture())

    assert_raise Ecto.NoResultsError, fn ->
      live(conn, ~p"/teams/#{team}/members/#{other.id}/edit")
    end
  end

  describe "on a D4H team" do
    setup %{conn: conn} do
      %{user: user, team: team} = user_with_team_fixture(%{team: %{d4h_access_key: "d4h_key"}})
      %{conn: log_in_user(conn, user), team: team}
    end

    test "there is no Add member, and adding 404s", %{conn: conn, team: team} do
      {:ok, list, _html} = live(conn, ~p"/teams/#{team}/members")
      refute has_element?(list, "#member-add")
      assert_raise Web.Status.NotFound, fn -> live(conn, ~p"/teams/#{team}/members/new") end
    end

    test "Change member has the details D4H takes, without access or leaving",
         %{conn: conn, team: team} do
      member = member_fixture(team, %{position: "MIT"})
      member_fixture(team, %{position: "GSTL"})
      member_fixture(team, %{position: "MIT"})

      {:ok, page, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}")
      assert has_element?(page, "#member-actions #member-edit")

      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/edit")
      # The combobox with free text: the text box is the field, the select only suggests.
      assert has_element?(lv, "#form_position-combobox[data-free-text] #form_position-clear")
      assert has_element?(lv, "input#form_position[name='form[position]'][value=MIT]")
      refute has_element?(lv, "#form_position-select[name]")
      assert has_element?(lv, "#form_position-select option:nth-child(2)[value=MIT]")
      assert has_element?(lv, "#form_position-select option[value=GSTL]")
      refute has_element?(lv, "#form_team_admin")
      refute has_element?(lv, "#member-retire")
    end

    test "saving sends D4H only what changed", %{conn: conn, team: team} do
      RecordsStub.stub(fn _method, _path, _body -> {200, RecordsStub.member_json(77)} end)

      member = member_fixture(team, %{d4h_status: "OPERATIONAL"})
      {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/members/#{member.id}/edit")

      lv
      |> form("#member-form", form: %{position: "Search Manager", ref_id: "SF 12"})
      |> render_submit()

      path = "/members/#{member.d4h_member_id}"
      assert_received {:records, "PATCH", ^path, body}
      assert body == %{"position" => "Search Manager", "ref" => "SF 12"}

      [row] = Repo.all(ChangeSetRow)
      assert {row.action, row.status, row.member_id} == {:update_member, :applied, member.id}
    end
  end
end
