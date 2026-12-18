defmodule Web.DemoFlowTest do
  # Try a demo (#857), from the button or the API to the delete. Records is stubbed.
  # sarduty-records' bin/check-sarduty sends the casts to a throwaway Records but never
  # runs the build, so the one test here that builds to the end is the only one that does.
  use Web.ConnCase
  use Oban.Testing, repo: App.Repo, engine: Oban.Engines.Lite

  import App.AccountsFixtures
  import App.DataFixtures
  import Phoenix.LiveViewTest
  import Swoosh.TestAssertions

  alias App.Accounts
  alias App.Accounts.User
  alias App.Adapter.D4H
  alias App.Adapter.D4H.DemoCast
  alias App.Model.DemoTeam
  alias App.Model.Organization
  alias App.Model.OrganizationAdmin
  alias App.Model.OutboxMessage
  alias App.Model.Team
  alias App.Model.TeamNotification
  alias App.Operation.BuildDemoTeam
  alias App.Operation.CreateDemo
  alias App.RecordsStub
  alias App.Repo
  alias App.Worker.DemoTeamsWorker
  alias App.Worker.ScheduleTeamSyncsWorker
  alias App.Worker.SyncTeamChangesWorker

  setup do
    key = Application.get_env(:sarduty, :records_sarduty_key)
    Application.put_env(:sarduty, :records_sarduty_key, "sarduty-key")
    Application.put_env(:sarduty, :demo_test_key, "test-key")

    on_exit(fn ->
      Application.put_env(:sarduty, :records_sarduty_key, key)
      Application.delete_env(:sarduty, :demo_test_key)
    end)

    :ok
  end

  defp ip, do: "10.7.#{System.unique_integer([:positive])}"

  defp start!(params \\ %{"name" => "Morgan Visitor"}) do
    {:ok, demo} = CreateDemo.call(params, ip: ip())
    demo
  end

  defp link(demo), do: ~p"/demo/open/#{DemoTeam.link_token(demo)}"

  # A demo is two Records teams, so its delete goes to Records first, and WESARA's copy
  # with the visitor as one of its organization admins (#963).
  defp built_demo(attrs \\ %{}) do
    team = team_fixture(%{d4h_api_host: D4H.records_host()})
    second = team_fixture(%{name: "Silver Basin SAR", d4h_api_host: D4H.records_host()})
    demo = start!()
    user = Repo.get!(User, demo.user_id)
    manager_fixture(team, %{email: user.email})
    member_fixture(team, %{name: "Cameron Ruiz"})

    organization =
      Repo.insert!(%{App.CoastRange.organization() | slug: "wesara-#{demo.id}"})

    Repo.insert!(%OrganizationAdmin{organization_id: organization.id, email: user.email})

    for t <- [team, second],
        do: t |> Ecto.Changeset.change(organization_id: organization.id) |> Repo.update!()

    demo =
      demo
      |> Ecto.Changeset.change(
        Map.merge(
          %{team_id: team.id, second_team_id: second.id, organization_id: organization.id},
          attrs
        )
      )
      |> Repo.update!()

    %{user: user, team: team, second: second, organization: organization, demo: demo}
  end

  test "the home page offers Try a demo once SAR Duty's Records key is set", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/")
    # A link on its own line, so Sign up a team and Log in share the row above it.
    assert has_element?(lv, "#start-top p.action a#start-top-demo", "Try a demo")
    refute has_element?(lv, "#start-top .home-cta #start-top-demo")

    Application.delete_env(:sarduty, :records_sarduty_key)
    {:ok, lv, _html} = live(conn, ~p"/")
    refute has_element?(lv, "#start-top-demo")
  end

  test "the home page offers Try a demo when logged in too", %{conn: conn} do
    user = user_fixture()
    team = team_fixture()
    manager_fixture(team, %{email: user.email})

    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/")
    assert has_element?(lv, "#start-top a", team.name)
    assert has_element?(lv, "#start-top-demo", "Try a demo")
  end

  test "/demo warns a logged-in user that a demo logs them out", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/demo")
    refute has_element?(lv, "#demo-logged-in")
    assert has_element?(lv, "#demo-start", "Start a demo")

    user = user_fixture()
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/demo")
    assert has_element?(lv, "#demo-logged-in", user.email)
    assert has_element?(lv, "#demo-logged-in", "private window")
    assert has_element?(lv, "#demo-start", "Log out and start a demo")
  end

  test "the button starts a demo and opens its link, with no email", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/demo")

    assert {:error, {:redirect, %{to: "/demo/open/" <> _token = to}}} =
             lv
             |> form("#demo-form", demo_start_view_model: %{name: "Morgan Visitor"})
             |> render_submit()

    refute_email_sent()

    demo = Repo.one!(DemoTeam)
    assert %DemoTeam{kind: :visitor, name: "Morgan Visitor", team_id: nil} = demo
    assert Repo.get!(User, demo.user_id).email == "visitor-#{demo.id}@example.com"

    conn = get(conn, to)
    assert redirected_to(conn) == ~p"/demo/building"
  end

  test "the name is optional, and a blank one gives the member a made-up name" do
    demo = start!(%{"name" => ""})
    assert DemoTeam.visitor_name(demo) == "Taylor Brooks"
  end

  test "the link logs in and builds; a failed build keeps nothing and offers Try again", %{
    conn: conn
  } do
    demo = start!()
    RecordsStub.stub(fn _method, _path, _body -> {500, %{"title" => "Down"}} end)

    conn = get(conn, link(demo))
    assert redirected_to(conn) == ~p"/demo/building"
    assert conn.resp_cookies["_sarduty_remember_me"]

    {:ok, lv, _html} = conn |> recycle() |> live(~p"/demo/building")
    assert render(lv) =~ "did not build"
    assert has_element?(lv, "#demo-retry")
    assert Repo.reload!(demo).team_id == nil
    assert_received {:records, "POST", "/v3/sarduty/demo-teams", %{"team" => _team}}
  end

  # Records' answer to a cast: the team, and an id for each key it names, options too.
  defp made(id, cast),
    do:
      {200,
       %{"id" => id, "key" => "k", "ids" => ids(id, cast), "organizationId" => 2_000_000_000}}

  defp ids(id, cast) do
    keys = for row <- cast["rows"], key <- [row["key"] | row["optionKeys"] || []], key, do: key
    keys |> Enum.with_index(1) |> Map.new(fn {key, i} -> {key, id * 1000 + i} end)
  end

  # Records' sync of a team made from `cast`, as `ids` named its rows: what Coast Range's
  # local rows link to. Silver Basin syncs the same rows, which nothing checks.
  defp synced(cast, ids) do
    cast["rows"]
    |> Enum.map(&{"/#{&1["resource"]}", read(&1["resource"], ids[&1["key"]], &1["body"])})
    |> Enum.reject(&is_nil(elem(&1, 1)))
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.update("/tags", RecordsStub.tags_json(), &(RecordsStub.tags_json() ++ &1))
  end

  defp read("members", id, body),
    do:
      RecordsStub.member_json(id, %{
        "name" => body["name"],
        "email" => %{"value" => body["email"]},
        "permission" => body["permission"] || "MEMBER"
      })

  defp read(resource, id, body) when resource in ~w(member-groups tags),
    do: %{"id" => id, "title" => body["title"]}

  defp read("equipment", id, body), do: body |> Map.take(~w(ref type status)) |> Map.put("id", id)

  defp read(resource, id, body) when resource in ~w(events exercises incidents) do
    kind = resource |> String.trim_trailing("s") |> String.capitalize()
    RecordsStub.activity_json(id, Map.put(body, "resourceType", kind))
  end

  defp read(_resource, _id, _body), do: nil

  test "when Records makes only the first team, it deletes that one there (#963)" do
    demo = start!()

    reply = fn
      "POST", _path, %{"team" => %{"title" => "Coast Range SAR"}} = cast ->
        made(41, cast)

      "POST", _path, _body ->
        {500, %{"title" => "Down"}}

      "DELETE", _path, _body ->
        {200, %{}}
    end

    RecordsStub.stub(reply)

    assert {:error, _reason} = BuildDemoTeam.call(demo, DateTime.utc_now(:second))
    assert_received {:records, "DELETE", "/v3/sarduty/teams/41", nil}
    assert Repo.aggregate(Team, :count) == 0
  end

  test "an answer without WESARA's field ids sends no second cast, and deletes the first" do
    demo = start!()

    reply = fn
      "POST", _path, _cast -> {200, %{"id" => 41, "key" => "k", "ids" => %{}}}
      "DELETE", _path, _body -> {200, %{}}
    end

    RecordsStub.stub(reply)

    assert {:error, _reason} = BuildDemoTeam.call(demo, DateTime.utc_now(:second))
    assert_received {:records, "POST", "/v3/sarduty/demo-teams", _cast}
    refute_received {:records, "POST", "/v3/sarduty/demo-teams", _cast}
    assert_received {:records, "DELETE", "/v3/sarduty/teams/41", nil}
  end

  test "a build that fails after Records made both teams keeps nothing, there or here" do
    demo = start!()

    reply = fn
      "POST", _path, %{"team" => %{"title" => "Coast Range SAR"}} = cast ->
        made(41, cast)

      "POST", _path, %{"team" => %{"organizationId" => 2_000_000_000}} = cast ->
        made(42, cast)

      "DELETE", _path, _body ->
        {200, %{}}
    end

    RecordsStub.stub(reply)

    # Records' sync answers no members, so adding Coast Range's cards fails.
    ExUnit.CaptureLog.capture_log(fn ->
      assert {:error, :build_failed} = BuildDemoTeam.call(demo, DateTime.utc_now(:second))
    end)

    assert_received {:records, "DELETE", "/v3/sarduty/teams/41", nil}
    assert_received {:records, "DELETE", "/v3/sarduty/teams/42", nil}
    assert Repo.aggregate(Team, :count) == 0
    assert Repo.aggregate(Organization, :count) == 0
    assert %DemoTeam{team_id: nil, second_team_id: nil} = Repo.reload!(demo)
  end

  # The only build that runs to the end here: #1067's logo_at broke only the last step.
  test "a build Records answers in full makes both teams, and WESARA with its logo" do
    demo = start!()
    now = DateTime.utc_now(:second)

    cast =
      DemoCast.cast(now, %{name: DemoTeam.visitor_name(demo), email: DemoTeam.visitor_email(demo)})

    reply = fn
      "POST", _path, %{"team" => %{"title" => "Coast Range SAR"}} = cast -> made(41, cast)
      "POST", _path, %{"team" => %{"organizationId" => 2_000_000_000}} = cast -> made(42, cast)
      "DELETE", _path, _body -> {200, %{}}
    end

    RecordsStub.stub(reply, synced(cast, ids(41, cast)))

    assert {:ok, %Team{name: "Coast Range SAR"} = team} = BuildDemoTeam.call(demo, now)
    assert %DemoTeam{team_id: team_id, second_team_id: second_id} = Repo.reload!(demo)
    assert team_id == team.id and is_integer(second_id)

    assert %Organization{logo_at: %DateTime{}} =
             Repo.get_by!(Organization, slug: "wesara-#{demo.id}")

    # Get help lists Alex Chen, though nobody on a demo has logged in (#847).
    assert team |> TeamNotification.get_recipients(:get_help, now) |> Enum.map(& &1.name) ==
             ["Alex Chen"]
  end

  test "a forged, expired, or deleted demo's link goes back to /demo", %{conn: conn} do
    demo = start!()
    past = DateTime.utc_now(:second) |> DateTime.add(-1, :minute)

    for path <- [~p"/demo/open/forged", link(demo)] do
      demo |> Ecto.Changeset.change(expires_at: past) |> Repo.update!()
      conn = get(conn, path)
      assert redirected_to(conn) == ~p"/demo"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "ended or was deleted"
    end
  end

  test "5 demos an hour per IP" do
    ip = ip()
    for _n <- 1..5, do: assert({:ok, _demo} = CreateDemo.call(%{}, ip: ip))
    assert CreateDemo.call(%{}, ip: ip) == {:error, :limited}
  end

  test "200 live visitors' demos in all; test demos don't count" do
    now = DateTime.utc_now(:second)
    expires = DateTime.add(now, 1, :day)

    Repo.insert_all(
      DemoTeam,
      for(
        _n <- 1..200,
        do: %{kind: :visitor, expires_at: expires, inserted_at: now, updated_at: now}
      )
    )

    assert CreateDemo.call(%{}, ip: ip()) == {:error, :full}
    assert {:ok, %DemoTeam{kind: :test}} = CreateDemo.call(%{}, kind: :test)
  end

  describe "the API" do
    test "POST /api/demos answers the link", %{conn: conn} do
      conn = post(conn, ~p"/api/demos", %{name: "Morgan Visitor"})

      assert %{"url" => url, "kind" => "visitor", "expires_at" => _} = json_response(conn, 201)
      assert url =~ ~r"/demo/open/[\w.-]+$"
      assert Repo.one!(DemoTeam).name == "Morgan Visitor"
    end

    test "the test key makes a test demo for the hours asked, 24 at most", %{conn: conn} do
      for {hours, expect} <- [{nil, 2}, {"6", 6}, {"100", 24}] do
        conn =
          conn
          |> put_req_header("authorization", "Bearer test-key")
          |> post(~p"/api/demos", %{hours: hours})

        assert %{"kind" => "test", "expires_at" => expires_at} = json_response(conn, 201)
        {:ok, expires_at, 0} = DateTime.from_iso8601(expires_at)
        assert_in_delta DateTime.diff(expires_at, DateTime.utc_now(), :hour), expect, 1
      end
    end

    test "a wrong key makes a visitor's demo", %{conn: conn} do
      conn = conn |> put_req_header("authorization", "Bearer nope") |> post(~p"/api/demos")
      assert %{"kind" => "visitor"} = json_response(conn, 201)
    end

    test "the limits answer 429 and 503", %{conn: conn} do
      conn = put_req_header(conn, "cf-connecting-ip", ip())
      for _n <- 1..5, do: post(conn, ~p"/api/demos")

      assert %{"error" => "Too many demos" <> _} =
               conn |> post(~p"/api/demos") |> json_response(429)

      Application.delete_env(:sarduty, :records_sarduty_key)

      assert %{"error" => "Try a demo is off" <> _} =
               build_conn() |> post(~p"/api/demos") |> json_response(503)
    end

    test "DELETE /api/demos/:token deletes the demo", %{conn: conn} do
      demo = start!()
      token = DemoTeam.link_token(demo)

      assert conn |> delete(~p"/api/demos/#{token}") |> response(204)
      refute Repo.reload(demo)
      refute Repo.get(User, demo.user_id)
      assert conn |> delete(~p"/api/demos/#{token}") |> json_response(404)
    end
  end

  test "a built demo opens its Dashboard, with the banner, its link, and its Outbox", %{
    conn: conn
  } do
    %{user: user, team: team, demo: demo} = built_demo()
    conn = log_in_user(conn, user)

    assert {:error, {:live_redirect, %{to: to}}} = live(conn, ~p"/demo/building")
    assert to == ~p"/teams/#{team}"

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}")
    assert has_element?(lv, "#demo-banner[phx-hook=DemoBanner]")
    assert has_element?(lv, "#demo-banner-full #demo-banner-collapse", "Show less")
    assert has_element?(lv, "#demo-banner-row #demo-expires", "Until")
    assert has_element?(lv, "#demo-banner-row #demo-banner-expand", "Show more")
    assert has_element?(lv, "#demo-banner-row #demo-row-outbox", "Outbox")
    assert has_element?(lv, "#demo-banner-row #demo-row-delete[data-confirm]")
    assert has_element?(lv, "#demo-link-copy[value*='/demo/open/']")
    refute has_element?(lv, "#demo-link a")
    assert has_element?(lv, "#demo-outbox", "Outbox")
    refute has_element?(lv, "#demo-outbox-new")
    refute has_element?(lv, "#demo-view-as")
    refute has_element?(lv, "#demo-signup")
    assert has_element?(lv, "#demo-delete[data-confirm]")
    assert Repo.reload!(demo).seen_at

    # The organization's space, where the visitor is an organization admin (#963).
    assert has_element?(lv, "#demo-organization", "WESARA")

    assert {:ok, org, _html} =
             lv |> element("#demo-organization-link") |> render_click() |> follow_redirect(conn)

    assert render(org) =~ "Silver Basin SAR"

    # The banner comes along, with the way back to the team.
    assert has_element?(org, "#demo-delete[data-confirm]")
    assert has_element?(org, "#demo-organization", "WESARA is its made-up organization")

    assert {:ok, _team, _html} =
             org |> element("#demo-team-link") |> render_click() |> follow_redirect(conn)
  end

  defp email!(team, subject) do
    [to: {"Cameron Ruiz", "cameron@example.com"}, subject: subject, text_body: "Hello"]
    |> Swoosh.Email.new()
    |> OutboxMessage.add_email!(team.id)
  end

  test "the banner's Outbox turns blue with what's new, and opening the Outbox clears it", %{
    conn: conn
  } do
    %{user: user, team: team} = built_demo()
    conn = log_in_user(conn, user)
    old = email!(team, "Your ID card")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/outbox")
    assert has_element?(lv, "#outbox-message-#{old.id} .badge", "New")
    refute has_element?(lv, "#demo-outbox-new")
    # An open Outbox sees what lands on it, so close it, as leaving the page would.
    GenServer.stop(lv.pid)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}")
    refute has_element?(lv, "#demo-outbox-new")

    new = email!(team, "Will you be there? Training night")
    OutboxMessage.add_text!("+16045550199", "A text", team.id)
    assert has_element?(lv, "#demo-outbox #demo-outbox-new.badge-warning", "2")
    refute has_element?(lv, "#demo-outbox.btn-primary")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/outbox")
    refute has_element?(lv, "#demo-outbox-new")
    assert has_element?(lv, "#outbox-message-#{new.id} .badge", "New")
    refute has_element?(lv, "#outbox-message-#{old.id} .badge")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/outbox")
    refute has_element?(lv, "#outbox-message-#{new.id} .badge")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}")
    assert has_element?(lv, "#demo-outbox", "Outbox")
    refute has_element?(lv, "#demo-outbox-new")
  end

  test "a burst of mail is one toast that says what arrived, with a link to the Outbox", %{
    conn: conn
  } do
    %{user: user, team: team} = built_demo()
    email!(team, "Before the page opened")
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}")

    # The hook waits a second after the first message; the test doesn't.
    for n <- 1..3, do: email!(team, "Will you be there? #{n}")
    OutboxMessage.add_text!("+16045550199", "A text", team.id)
    send(lv.pid, :demo_outbox_arrived)

    assert has_element?(lv, "#outbox-arrived-1", "3 emails and 1 text arrived in your Outbox.")
    assert has_element?(lv, ~s|#outbox-arrived-open[href="/teams/#{team.subdomain}/outbox"]|)

    email!(team, "Removed")
    send(lv.pid, :demo_outbox_arrived)
    assert has_element?(lv, "#outbox-arrived-2", "1 email arrived in your Outbox.")
    refute has_element?(lv, "#outbox-arrived-1")

    send(lv.pid, :demo_outbox_arrived)
    assert has_element?(lv, "#outbox-arrived-2")
  end

  test "the Outbox's list gets the toast too, with no link to itself", %{conn: conn} do
    %{user: user, team: team} = built_demo()
    {:ok, lv, _html} = conn |> log_in_user(user) |> live(~p"/teams/#{team}/outbox")

    email!(team, "Will you be there?")
    send(lv.pid, :demo_outbox_arrived)

    assert has_element?(lv, "#outbox-arrived-1", "1 email arrived in your Outbox.")
    refute has_element?(lv, "#outbox-arrived-open")
  end

  test "the Outbox lists a demo's email, shows it, and serves its HTML sandboxed", %{
    conn: conn
  } do
    %{user: user, team: team} = built_demo()
    conn = log_in_user(conn, user)

    message =
      [
        to: {"Cameron Ruiz", "cameron@example.com"},
        subject: "Will you be there? Training night",
        text_body: "Reply: https://sarduty.com/replies/abc",
        html_body: "<p>Reply</p>"
      ]
      |> Swoosh.Email.new()
      |> OutboxMessage.add_email!(team.id)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/outbox")
    assert has_element?(lv, "#outbox-message-#{message.id}", "Training night")

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/outbox/#{message.id}")
    assert has_element?(lv, "#outbox-to", "Cameron Ruiz")
    assert has_element?(lv, "#outbox-html p", "Reply")

    text =
      OutboxMessage.add_text!("+16045550199", "Reply: https://sarduty.com/replies/abc", team.id)

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/outbox/#{text.id}")
    assert has_element?(lv, "#outbox-from", "SAR Duty")
    assert has_element?(lv, ~s|#outbox-text a[href="https://sarduty.com/replies/abc"]|)
  end

  test "an email's attachment opens from its Outbox page; another demo's is a 404", %{
    conn: conn
  } do
    %{user: user, team: team} = built_demo()
    conn = log_in_user(conn, user)

    message =
      [to: {"Cameron Ruiz", "cameron@example.com"}, subject: "2025 letter", text_body: "Hi"]
      |> Swoosh.Email.new()
      |> Swoosh.Email.attachment(
        Swoosh.Attachment.new({:data, "%PDF-1.7"},
          filename: "letter.pdf",
          content_type: "application/pdf"
        )
      )
      |> OutboxMessage.add_email!(team.id)

    [attachment] = message.attachments
    path = ~p"/teams/#{team}/outbox/#{message.id}/attachments/#{attachment.id}"

    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}/outbox/#{message.id}")
    assert has_element?(lv, ~s|#outbox-attachment-#{attachment.id}[href="#{path}"]|, "letter.pdf")

    conn = get(conn, path)
    assert conn.resp_body == "%PDF-1.7"
    assert get_resp_header(conn, "content-type") == ["application/pdf"]
    assert get_resp_header(conn, "content-disposition") == [~s(inline; filename="letter.pdf")]

    %{team: other} = built_demo()
    theirs = email!(other, "Theirs")

    assert_raise Web.Status.NotFound, fn ->
      conn
      |> recycle()
      |> get(~p"/teams/#{team}/outbox/#{theirs.id}/attachments/#{attachment.id}")
    end
  end

  test "another demo's message 404s in this demo's Outbox", %{conn: conn} do
    %{user: user, team: team} = built_demo()
    %{team: other} = built_demo()

    theirs =
      [to: "a@example.com", html_body: "<p>x</p>"]
      |> Swoosh.Email.new()
      |> OutboxMessage.add_email!(other.id)

    conn = log_in_user(conn, user)

    assert_raise Web.Status.NotFound, fn -> live(conn, ~p"/teams/#{team}/outbox/#{theirs.id}") end
  end

  test "a real team has no demo banner and no Outbox", %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()
    conn = log_in_user(conn, user)
    {:ok, lv, _html} = live(conn, ~p"/teams/#{team}")
    refute has_element?(lv, "#demo-banner")
    assert_raise Web.Status.NotFound, fn -> live(conn, ~p"/teams/#{team}/outbox") end
  end

  test "Delete this demo deletes it in SAR Duty and Records, with its user, and logs out", %{
    conn: conn
  } do
    %{user: user, team: team, demo: demo} = built_demo()
    RecordsStub.stub(fn "DELETE", _path, _body -> {200, %{}} end)

    conn = conn |> log_in_user(user) |> delete(~p"/teams/#{team}/demo")

    assert redirected_to(conn) == ~p"/"
    refute Repo.get(Team, team.id)
    refute Repo.get(Team, demo.second_team_id)
    refute Repo.get(Organization, demo.organization_id)
    refute Repo.reload(demo)
    refute Accounts.get_user_by_email(user.email)
    assert_received {:records, "DELETE", "/v3/sarduty/teams/" <> _, nil}
    assert_received {:records, "DELETE", "/v3/sarduty/teams/" <> _, nil}
  end

  test "only the demo's visitor deletes it", %{conn: conn} do
    %{team: team} = built_demo()
    other = App.AccountsFixtures.user_fixture()
    manager_fixture(team, %{email: other.email})

    assert_raise Web.Status.NotFound, fn ->
      conn |> log_in_user(other) |> delete(~p"/teams/#{team}/demo")
    end

    assert Repo.get(Team, team.id)
  end

  test "the hourly job deletes demos past their time, built or never opened" do
    %{team: team, demo: demo} = built_demo()
    unopened = start!()
    RecordsStub.stub(fn "DELETE", _path, _body -> {200, %{}} end)

    :ok = DateTime.utc_now(:second) |> DateTime.add(2, :day) |> DemoTeamsWorker.run()
    assert Repo.get(Team, team.id)

    :ok = DateTime.utc_now(:second) |> DateTime.add(4, :day) |> DemoTeamsWorker.run()
    refute Repo.get(Team, team.id)
    refute Repo.get(Team, demo.second_team_id)
    refute Repo.get(Organization, demo.organization_id)
    refute Repo.reload(demo)
    refute Repo.reload(unopened)
  end

  test "the 10-minute sync takes a demo only while someone has it open" do
    now = DateTime.utc_now(:second)
    %{team: team} = built_demo(%{seen_at: DateTime.add(now, -2, :hour)})
    team |> Ecto.Changeset.change(d4h_team_id: 1, d4h_access_key: "key") |> Repo.update!()

    synced? = fn ->
      Oban.Testing.with_testing_mode(:manual, fn ->
        :ok = ScheduleTeamSyncsWorker.perform(%Oban.Job{})

        [worker: SyncTeamChangesWorker]
        |> all_enqueued()
        |> Enum.any?(&(&1.args["team_id"] == team.id))
      end)
    end

    refute synced?.()
    team |> DemoTeam.for_team() |> DemoTeam.seen!(now)
    assert synced?.()
  end
end
