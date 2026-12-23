defmodule Web.UserLoginLiveTest do
  use Web.ConnCase

  import App.AccountsFixtures
  import App.DataFixtures
  import Phoenix.LiveViewTest

  test "without Twilio, asks for an email only", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/login")

    assert has_element?(lv, ~s(#login_form input[name="user[login]"][type=email]))
    refute has_element?(lv, "#login_form input[type=password]")
  end

  test "offers passkeys in the box and on Use a passkey (#129)", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/login")

    assert has_element?(
             lv,
             ~s(#login_form input[name="user[login]"][autocomplete="email webauthn"])
           )

    assert has_element?(lv, "#passkey-login[phx-hook=PasskeyLogin]")
    assert has_element?(lv, "#passkey-login-button", "Use a passkey")

    assert has_element?(
             lv,
             ~s(#passkey_form[action="/login/passkey"] input[name="passkey[signature]"])
           )
  end

  test "says so when the browser could not use a passkey", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/login")

    assert render_hook(lv, "passkey-failed", %{}) =~ "Your browser could not use a passkey."
  end

  test "the bar doesn't repeat Log in on the login pages, and has it elsewhere", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/login")
    refute has_element?(lv, "#nav-login")

    conn = Phoenix.ConnTest.init_test_session(conn, %{login_email: "pat@example.com"})
    {:ok, lv, _html} = live(conn, ~p"/login/code")
    refute has_element?(lv, "#nav-login")

    {:ok, lv, _html} = live(build_conn(), ~p"/signup")
    assert has_element?(lv, "#nav-login")
  end

  test "submitting hands the form to the controller", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/login")

    refute has_element?(lv, "#login_submit[disabled]")

    form = form(lv, "#login_form", user: %{login: "pat@example.com"})
    render_submit(form)

    # Busy until the POST below leaves the page.
    assert has_element?(lv, "#login_submit[disabled]", "Sending…")

    conn = follow_trigger_action(form, conn)
    assert redirected_to(conn) == ~p"/login/code"
  end

  test "the code page shows the email from the session, and stays on refresh", %{conn: conn} do
    conn = Phoenix.ConnTest.init_test_session(conn, %{login_email: "pat@example.com"})

    {:ok, lv, _html} = live(conn, ~p"/login/code")
    assert has_element?(lv, "#login-code", "pat@example.com")

    assert has_element?(
             lv,
             ~s(#login_code_form input[name="user[code]"][autocomplete=one-time-code])
           )

    assert has_element?(
             lv,
             ~s(#login_code_form input[name="user[remember_me]"][type=checkbox])
           )

    refute has_element?(lv, ~s(#login_code_form input[name="user[remember_me]"][checked]))
    refute has_element?(lv, "#login-webotp")

    {:ok, lv, _html} = live(conn, ~p"/login/code")
    assert has_element?(lv, "#login-code", "pat@example.com")
  end

  test "sign-up links to the code page with the email in the query", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/login/code?email=pat@example.com")

    assert has_element?(
             lv,
             ~s(#login_code_form input[name="user[email]"][value="pat@example.com"])
           )
  end

  test "submitting the code hands it to the controller", %{conn: conn} do
    conn = Phoenix.ConnTest.init_test_session(conn, %{login_email: "pat@example.com"})
    {:ok, lv, _html} = live(conn, ~p"/login/code")

    refute has_element?(lv, "#login_code_submit[disabled]")

    form = form(lv, "#login_code_form", user: %{code: "123456", remember_me: "true"})
    render_submit(form)

    assert has_element?(lv, "#login_code_form[phx-trigger-action]")
    assert has_element?(lv, "#login_code_submit[disabled]", "Logging in…")
  end

  test "Send a new code after 5 wrong ones sends one that works, with Remember me kept",
       %{conn: conn} do
    %{user: user} = user_with_team_fixture()
    code = login_code_fixture(user.email)
    wrong = if code == "00000000", do: "11111111", else: "00000000"
    params = %{"email" => user.email, "code" => wrong, "remember_me" => "true"}

    conn =
      Enum.reduce(1..5, conn, fn _, conn ->
        conn |> recycle() |> post(~p"/login", %{"user" => params})
      end)

    {:ok, lv, _html} = live(recycle(conn), ~p"/login/code")
    assert has_element?(lv, ~s(#login_code_form input[name="user[remember_me]"][checked]))

    conn = lv |> form("#new_code_form") |> submit_form(recycle(conn))
    assert redirected_to(conn) == ~p"/login/code"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "a new code is on its way"
    assert get_session(conn, :login_remember_me)

    assert_received {:email, %{subject: subject}}
    [_, first, last] = Regex.run(~r/(\d{4}) (\d{4})/, subject)
    params = %{"email" => user.email, "code" => first <> last}
    conn = conn |> recycle() |> post(~p"/login", %{"user" => params})
    assert get_session(conn, :user_token)
  end

  test "Send a new code says the same to an email that may not log in, and takes the tick",
       %{conn: conn} do
    conn = Phoenix.ConnTest.init_test_session(conn, %{login_email: "stranger@example.com"})
    {:ok, lv, _html} = live(conn, ~p"/login/code")

    lv |> element("#user_remember_me") |> render_change(%{user: %{remember_me: "true"}})

    conn = lv |> form("#new_code_form") |> submit_form(conn)
    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "a new code is on its way"
    assert get_session(conn, :login_email) == "stranger@example.com"
    assert get_session(conn, :login_remember_me)
    refute_received {:email, _email}
  end

  test "the code page without an email goes to the login form", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/login"}}} = live(conn, ~p"/login/code")
  end

  describe "text login" do
    test "with Twilio, one field takes an email or a number", %{conn: conn} do
      text_login_fixture()
      {:ok, lv, _html} = live(conn, ~p"/login")

      assert has_element?(
               lv,
               ~s(#login_form input[name="user[login]"][type=text][autocomplete="username webauthn"])
             )

      assert has_element?(lv, "#login_form label", "Email or mobile number")
    end

    test "submitting a number hands the form to the controller", %{conn: conn} do
      text_login_fixture()
      {:ok, lv, _html} = live(conn, ~p"/login")

      form = form(lv, "#login_form", user: %{login: "604-555-1234"})
      render_submit(form)

      conn = follow_trigger_action(form, conn)
      assert redirected_to(conn) == ~p"/login/code"
      assert get_session(conn, :login_phone) == "+16045551234"
    end

    test "the code page shows the number and sends it with the code", %{conn: conn} do
      conn = Phoenix.ConnTest.init_test_session(conn, %{login_phone: "+16045551234"})

      {:ok, lv, _html} = live(conn, ~p"/login/code")

      assert has_element?(lv, "#login-code", "604-555-1234")

      assert has_element?(
               lv,
               ~s(#login_code_form input[name="user[phone]"][value="+16045551234"])
             )

      refute has_element?(lv, ~s(#login_code_form input[name="user[email]"]))
      assert has_element?(lv, ~s(#login_code_form #login-webotp[phx-hook=WebOTP]))
    end
  end
end
