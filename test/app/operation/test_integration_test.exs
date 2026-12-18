defmodule App.Operation.TestIntegrationTest do
  use App.DataCase

  import App.AccountsFixtures
  import Swoosh.TestAssertions

  alias App.Model.Event
  alias App.Operation.TestIntegration

  setup do
    %{user: user_fixture(%{email: "alex.chen@example.com"})}
  end

  defp last_event(service), do: Event.get_last_by(:integration_tested, "service")[service]

  test "each test is saved as an event with its outcome, never what was typed", %{user: user} do
    assert {:ok, "sent", _} = TestIntegration.call("email", %{"to" => "sam@example.com"}, user)

    event = last_event("email")
    assert event.data == %{"service" => "email", "outcome" => "sent"}
    assert event.user_id == user.id
    assert is_integer(event.duration_ms)
  end

  test "email: sends the test email to the address typed", %{user: user} do
    assert {:ok, "sent", "Test email sent to sam@example.com."} =
             TestIntegration.call("email", %{"to" => " sam@example.com "}, user)

    assert_email_sent(fn email ->
      assert email.to == [{"", "sam@example.com"}]
      assert email.subject == "Test email from SAR Duty"
      assert email.text_body =~ "sent by alex.chen@example.com"
    end)

    assert {:error, "failed", "Test email not sent. Type an email address."} =
             TestIntegration.call("email", %{"to" => "sam"}, user)
  end

  @tag :capture_log
  test "texts: Twilio's own reason when it refuses", %{user: user} do
    text_login_fixture()

    Req.Test.stub(App.Adapter.Twilio, fn conn ->
      conn
      |> Plug.Conn.put_status(400)
      |> Req.Test.json(%{
        "code" => 21_211,
        "message" => "The 'To' number is not a valid phone number."
      })
    end)

    assert {:error, "failed",
            "Test text not sent. Twilio says The 'To' number is not a valid phone number (21211)."} =
             TestIntegration.call("texts", %{"to" => "604-555-0112"}, user)

    assert {:error, "failed", "Test text not sent. Type a mobile number."} =
             TestIntegration.call("texts", %{"to" => "12"}, user)
  end

  test "texts: sends to the number typed", %{user: user} do
    text_login_fixture()

    Req.Test.stub(App.Adapter.Twilio, fn conn ->
      conn |> Plug.Conn.put_status(201) |> Req.Test.json(%{"sid" => "SM1"})
    end)

    assert {:ok, "sent", "Test text sent to 604-555-0112."} =
             TestIntegration.call("texts", %{"to" => "604-555-0112"}, user)
  end

  test "a service this server doesn't have isn't called, and saves no event", %{user: user} do
    refute TestIntegration.set_up?("errors")
    assert TestIntegration.set_up?("email")

    assert {:error, "failed", "Test error not sent. Honeybadger is off on this server."} =
             TestIntegration.call("errors", %{}, user)

    assert last_event("errors") == nil
  end

  describe "files" do
    test "isn't set up on a store on disk, or with none", %{user: user} do
      refute TestIntegration.set_up?("files")

      assert {:error, "failed", "Files not checked. This server does not keep files in S3."} =
               TestIntegration.call("files", %{}, user)
    end

    test "puts a file tagged expires=2d, reads it back, checks the tag, and deletes it", %{
      user: user
    } do
      App.FileStoreOff.use_s3()
      test = self()

      Req.Test.stub(App.Adapter.FileStore, fn conn ->
        conn = Plug.Conn.fetch_query_params(conn)
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        if body != "", do: Process.put(:file, body)
        send(test, {conn.method, conn.request_path, conn.query_params, conn.req_headers})

        case {conn.method, conn.query_params} do
          {"GET", %{"tagging" => _}} ->
            Plug.Conn.send_resp(
              conn,
              200,
              "<Tagging><TagSet><Tag><Key>expires</Key><Value>2d</Value></Tag></TagSet></Tagging>"
            )

          {"GET", _params} ->
            Plug.Conn.send_resp(conn, 200, Process.get(:file))

          {"PUT", _params} ->
            Plug.Conn.send_resp(conn, 200, "")

          {"DELETE", _params} ->
            Plug.Conn.send_resp(conn, 204, "")
        end
      end)

      assert {:ok, "works", message} = TestIntegration.call("files", %{}, user)
      assert message =~ "Files work. A test file went to sarduty-files-test and back in"

      assert_received {"PUT", "/site/integration-test/" <> _ = path, _, headers}
      assert {"x-amz-tagging", "expires=2d"} in headers
      assert_received {"GET", ^path, params, _} when params == %{}
      assert_received {"GET", ^path, %{"tagging" => _}, _}
      assert_received {"DELETE", ^path, _, _}

      assert last_event("files").data["outcome"] == "works"
    end

    test "says what failed, as S3 put it", %{user: user} do
      App.FileStoreOff.use_s3()

      Req.Test.stub(App.Adapter.FileStore, fn conn ->
        Plug.Conn.send_resp(conn, 403, "<Error><Code>AccessDenied</Code></Error>")
      end)

      assert {:error, "failed", "Test file not saved. S3 answered 403 AccessDenied."} =
               TestIntegration.call("files", %{}, user)
    end
  end

  test "website: fetches /health", %{user: user} do
    Req.Test.stub(App.Adapter.Website, fn conn ->
      assert conn.request_path == "/health"
      Plug.Conn.send_resp(conn, 200, "ok")
    end)

    assert {:ok, "works", _} = TestIntegration.call("website", %{}, user)

    Req.Test.stub(App.Adapter.Website, &Plug.Conn.send_resp(&1, 503, "database down"))

    assert {:error, "failed", message} = TestIntegration.call("website", %{}, user)
    assert message =~ "503 database down"
  end

  test "jobs: an empty job runs on every queue", %{user: user} do
    assert {:ok, "works", message} = TestIntegration.call("jobs", %{}, user)
    assert message =~ "All 6 queues ran a test job"
    assert message =~ "The sync hasn't run yet."
  end

  test "maps: asks Mapbox whether the token is valid, and nothing else", %{user: user} do
    Req.Test.stub(App.Adapter.Mapbox, fn conn ->
      assert conn.request_path == "/tokens/v2"
      Req.Test.json(conn, %{"code" => "TokenValid", "token" => %{"user" => "sarduty"}})
    end)

    assert {:ok, "works", "The Mapbox token works. It belongs to the sarduty account."} =
             TestIntegration.call("maps", %{}, user)

    Req.Test.stub(App.Adapter.Mapbox, fn conn ->
      conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{"code" => "TokenRevoked"})
    end)

    assert {:error, "failed", "The Mapbox token doesn't work. Mapbox says TokenRevoked."} =
             TestIntegration.call("maps", %{}, user)
  end

  test "health: a log ping on each set-up check", %{user: user} do
    assert {:error, "failed", _} = TestIntegration.call("health", %{}, user)

    Application.put_env(:sarduty, :healthchecks_url, "https://hc.test/refresh")
    on_exit(fn -> Application.delete_env(:sarduty, :healthchecks_url) end)

    Req.Test.stub(App.Adapter.Healthchecks, fn conn ->
      assert conn.method == "POST"
      assert conn.request_path == "/refresh/log"
      Plug.Conn.send_resp(conn, 200, "OK")
    end)

    assert {:ok, "sent", message} = TestIntegration.call("health", %{}, user)
    assert message =~ "1 check has a line in its log"
  end

  test "d4h: needs a team with a key", %{user: user} do
    assert {:error, "failed", "Key not checked. Pick a team."} =
             TestIntegration.call("d4h", %{"team_id" => ""}, user)
  end

  test "wallets: say when they aren't set up", %{user: user} do
    assert {:error, "failed", _} = TestIntegration.call("apple", %{}, user)
    assert {:error, "failed", _} = TestIntegration.call("google", %{}, user)
  end

  test "ai: asks the report model, and says when the month's credit is spent", %{user: user} do
    test = self()

    Req.Test.stub(App.Adapter.Claude, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:model, Jason.decode!(body)["model"]})
      Req.Test.json(conn, %{"content" => [%{"type" => "text", "text" => "OK"}]})
    end)

    assert {:ok, "works", "The Claude API key works. " <> _} =
             TestIntegration.call("ai", %{}, user)

    assert_received {:model, "claude-sonnet-5-5"}

    Req.Test.stub(App.Adapter.Claude, fn conn ->
      conn
      |> Plug.Conn.put_status(400)
      |> Req.Test.json(%{
        "error" => %{
          "type" => "invalid_request_error",
          "message" => "Your credit balance is too low."
        }
      })
    end)

    assert {:error, "failed", "The Claude API key works, but this month's credit is spent."} =
             TestIntegration.call("ai", %{}, user)
  end
end
