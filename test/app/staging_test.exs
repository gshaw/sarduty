defmodule App.StagingTest do
  # Not async: staging is on for the whole app while these run.
  use Web.ConnCase

  import App.AccountsFixtures
  import App.DataFixtures
  import Phoenix.LiveViewTest
  import Swoosh.TestAssertions

  alias App.Adapter.D4H
  alias App.Adapter.Twilio
  alias App.Mailer
  alias App.Model.OutboxMessage
  alias App.Model.Team
  alias App.Repo
  alias App.Staging

  @moduletag staging: "pat@example.com, +16045550100"

  setup %{staging: list} do
    put_env(Staging, on: list != nil, send_to: Staging.parse_list(list || ""))
    put_env(:records_host, "staging-records.example.com")
  end

  defp put_env(key, value) do
    old = Application.fetch_env(:sarduty, key)
    Application.put_env(:sarduty, key, value)

    on_exit(fn ->
      case old do
        {:ok, old} -> Application.put_env(:sarduty, key, old)
        :error -> Application.delete_env(:sarduty, key)
      end
    end)
  end

  defp email(to) do
    Swoosh.Email.new(to: to, from: "noreply@sarduty.com", subject: "Hello", text_body: "Hello")
  end

  defp kept, do: :all |> OutboxMessage.list() |> Enum.map(& &1.to)

  test "email goes out only when everyone on it is on the list" do
    team = team_fixture()

    for mark <- [&Mailer.for_team(&1, team), &Mailer.for_no_team/1] do
      "Pat@Example.com" |> email() |> mark.() |> Mailer.deliver()
      assert_email_sent(to: "Pat@Example.com")

      "sam@example.com" |> email() |> mark.() |> Mailer.deliver()
      ["pat@example.com", "sam@example.com"] |> email() |> mark.() |> Mailer.deliver()

      "pat@example.com"
      |> email()
      |> Swoosh.Email.bcc("sam@example.com")
      |> mark.()
      |> Mailer.deliver()

      refute_email_sent()
    end

    assert length(kept()) == 6
  end

  @tag staging: ""
  test "with nobody listed, nothing goes out" do
    "pat@example.com" |> email() |> Mailer.for_no_team() |> Mailer.deliver()
    refute_email_sent()
    assert kept() == ["pat@example.com"]
  end

  test "a text goes out only to a number on the list" do
    put_env(Twilio,
      account_sid: "a",
      api_key_sid: "b",
      api_key_secret: "c",
      from_number: "+16045550199",
      deliver: true,
      plug: {Req.Test, Twilio}
    )

    test = self()

    Req.Test.stub(Twilio, fn conn ->
      send(test, :texted)
      conn |> Plug.Conn.put_status(201) |> Req.Test.json(%{})
    end)

    assert Twilio.send_sms("+16045550100", "Hi", :no_team) == :ok
    assert_received :texted
    assert Twilio.send_sms("+16045550101", "Hi", :no_team) == :ok
    refute_received :texted
    assert kept() == ["+16045550101"]
  end

  test "a copy's Records teams move to staging's Records, and D4H's stay" do
    records = team_fixture(%{d4h_api_host: "records.sarduty.com"})
    d4h = team_fixture(%{d4h_api_host: "api.team-manager.ca.d4h.com"})

    assert Staging.move_records_teams() == :ok
    assert Team |> Repo.get!(records.id) |> D4H.records?()
    assert Repo.get!(Team, d4h.id).d4h_api_host == "api.team-manager.ca.d4h.com"
  end

  test "nothing calls production's Records, even for a team added later" do
    team = team_fixture(%{d4h_api_host: "records.sarduty.com"})
    assert_raise RuntimeError, ~r/Records/, fn -> D4H.build_context_from_team(team) end

    assert_raise RuntimeError, ~r/Records/, fn ->
      D4H.fetch_whoami(access_key: "key", api_host: "records.sarduty.com")
    end
  end

  test "a database is staging's by its name, not its server's" do
    assert Staging.database?("ecto://app:pw@db.example.com:5432/sarduty_staging?ssl=true")
    refute Staging.database?("ecto://staging:staging@staging.example.com/sarduty_production")
  end

  test "it doesn't start on production's Records" do
    put_env(:records_host, "records.sarduty.com")
    assert_raise RuntimeError, ~r/RECORDS_HOST/, fn -> Staging.move_records_teams() end
  end

  test "pages say Staging and keep search engines out", %{conn: conn} do
    conn = get(conn, ~p"/login")
    assert html_response(conn, 200) =~ ~s(id="staging")
    assert get_resp_header(conn, "x-robots-tag") == ["noindex, nofollow"]
  end

  test "the Outbox is for SAR Duty admins", %{conn: conn} do
    "sam@example.com" |> email() |> Mailer.for_no_team() |> Mailer.deliver()

    {:ok, view, _html} =
      conn |> log_in_user(user_fixture(%{is_admin: true})) |> live(~p"/admin/outbox")

    assert has_element?(view, "#outbox", "sam@example.com")

    assert_raise Web.Status.NotFound, fn ->
      conn |> log_in_user(user_fixture()) |> live(~p"/admin/outbox")
    end

    assert {:error, {:redirect, _to}} = live(conn, ~p"/admin/outbox")
  end

  @tag staging: nil
  test "off staging, everyone gets theirs and there is no Outbox page or badge", %{conn: conn} do
    "sam@example.com" |> email() |> Mailer.for_no_team() |> Mailer.deliver()
    assert_email_sent(to: "sam@example.com")

    team = team_fixture(%{d4h_api_host: "records.sarduty.com"})
    Staging.move_records_teams()
    assert Repo.get!(Team, team.id).d4h_api_host == "records.sarduty.com"

    refute conn |> get(~p"/login") |> html_response(200) =~ ~s(id="staging")

    assert_raise Web.Status.NotFound, fn ->
      conn |> log_in_user(user_fixture(%{is_admin: true})) |> live(~p"/admin/outbox")
    end
  end
end
