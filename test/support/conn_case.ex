defmodule Web.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use Web.ConnCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      # The default endpoint for testing
      @endpoint Web.Endpoint

      use Web, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn
      import Phoenix.ConnTest
      import Web.ConnCase
    end
  end

  setup tags do
    App.DataCase.setup_sandbox(tags)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end

  @doc """
  Setup helper that registers and logs in users.

      setup :register_and_log_in_user

  It stores an updated connection and a registered user in the
  test context.
  """
  def register_and_log_in_user(%{conn: conn}) do
    user = App.AccountsFixtures.user_fixture()
    %{conn: log_in_user(conn, user), user: user}
  end

  @doc """
  Logs the given `user` into the `conn`.

  It returns an updated `conn`.
  """
  def log_in_user(conn, user) do
    token = App.Accounts.generate_user_session_token(user)

    conn
    |> Phoenix.ConnTest.init_test_session(%{})
    |> Plug.Conn.put_session(:user_token, token)
  end

  # What an open activity page and the Dashboard send themselves to reload (#1183).
  @reloads [:reload_activity, :reload_dashboard]

  @doc """
  Runs `change`, a change made elsewhere, and returns once the open activity page or
  Dashboard `lv` reloaded for it and drew again (#1183). Returns how many times it
  reloaded, waiting `ms` past the first for more.
  """
  def reloads(lv, change, ms \\ 0) do
    :erlang.trace(lv.pid, true, [:receive])
    change.()

    receive do
      {:trace, _pid, :receive, message} when message in @reloads -> :ok
    after
      2000 -> raise "the page didn't reload"
    end

    Process.sleep(ms)
    :erlang.trace(lv.pid, false, [:receive])
    Phoenix.LiveViewTest.render(lv)
    1 + count_reloads()
  end

  defp count_reloads do
    receive do
      {:trace, _pid, :receive, message} when message in @reloads -> 1 + count_reloads()
      {:trace, _pid, :receive, _other} -> count_reloads()
    after
      0 -> 0
    end
  end
end
