defmodule App.RateLimitTest do
  use App.DataCase

  alias App.Clock
  alias App.Model.Event
  alias App.Model.RateCount
  alias App.RateLimit
  alias App.Worker.PruneEventsWorker
  alias Web.LoginLimit

  @hour :timer.hours(1)
  @now ~U[2026-12-16 10:59:59Z]

  describe "inc/3" do
    test "two adding at once get different counts" do
      counts =
        1..40
        |> Task.async_stream(fn _ -> RateLimit.inc("key", @hour, 100) end, max_concurrency: 40)
        |> Enum.map(fn {:ok, count} -> count end)

      assert Enum.sort(counts) == Enum.to_list(1..40)
    end

    test "each key counts on its own" do
      assert RateLimit.inc("a", @hour, 5) == 1
      assert RateLimit.inc("b", @hour, 5) == 1
      assert RateLimit.inc("a", @hour, 5) == 2
      assert RateLimit.get("a", @hour) == 2
      assert RateLimit.get("c", @hour) == 0
    end

    test "stops at the last count, and from there only reads" do
      assert for(_ <- 1..3, do: RateLimit.inc("key", @hour, 3)) == [1, 2, 3]

      assert {[4, 4], queries} =
               queries(fn -> for(_ <- 1..2, do: RateLimit.inc("key", @hour, 3)) end)

      assert writes(queries) == []
      assert RateLimit.get("key", @hour) == 3
    end

    test "an add that loses the race for the last count gets none" do
      ends = ~U[2026-12-16 11:00:00Z]
      assert RateCount.add("key", ends, 1) == 1
      assert RateCount.add("key", ends, 1) == nil
      assert RateCount.get("key", ends) == 1
    end

    test "a new window starts at 0, with the old row still there" do
      Clock.freeze(@now)
      for _ <- 1..3, do: RateLimit.inc("key", @hour, 3)

      Clock.freeze(~U[2026-12-16 11:00:00Z])
      assert RateLimit.get("key", @hour) == 0
      assert RateLimit.inc("key", @hour, 3) == 1
      assert Repo.aggregate(RateCount, :count) == 2
    end
  end

  describe "a login flood" do
    @source %{client_ip: "203.0.113.7", user_agent: nil}

    test "past the caps only reads" do
      for _ <- 1..21, do: request("flood@example.com")

      assert {false, queries} = queries(fn -> request("flood@example.com") end)
      assert queries != []
      assert writes(queries) == []
    end

    test "from one IP past its cap only reads, even for an email it hasn't tried" do
      for n <- 1..21, do: request("flood-#{n}@example.com")
      assert Event.count_since(:login_code_limited, ~U[2026-01-01 00:00:00Z]) == 1

      assert {false, queries} = queries(fn -> request("flood-22@example.com") end)
      assert queries != []
      assert writes(queries) == []
      assert Event.count_since(:login_code_limited, ~U[2026-01-01 00:00:00Z]) == 1
    end

    test "keeps no email or number as text" do
      request("Member@Example.com")
      request({:phone, "+16045550123"})

      keys = RateCount |> Repo.all() |> Enum.map(& &1.key)

      assert Enum.sort(keys) == [
               "login:email:" <> Event.who("member@example.com"),
               "login:ip:203.0.113.7",
               "login:phone:" <> Event.who({:phone, "+16045550123"})
             ]
    end

    defp request(who), do: LoginLimit.request(@source, who, "203.0.113.7", "email")
  end

  test "the nightly prune deletes counts whose window is over" do
    now = DateTime.utc_now(:second)
    current = DateTime.add(now, 5, :minute)
    RateCount.add("over", DateTime.add(now, -1, :minute), 5)
    RateCount.add("just over", now, 5)
    RateCount.add("current", current, 5)

    assert :ok = PruneEventsWorker.perform(%Oban.Job{})
    assert [%RateCount{key: "current"}] = Repo.all(RateCount)
  end

  describe "ip_key/1" do
    test "an IPv4 address counts on its own" do
      assert RateLimit.ip_key("203.0.113.7") == "203.0.113.7"
      refute RateLimit.ip_key("203.0.113.7") == RateLimit.ip_key("203.0.113.8")
    end

    test "IPv6 addresses in one /64 share a key" do
      a = RateLimit.ip_key("2001:db8:1:2:aaaa::1")
      b = RateLimit.ip_key("2001:db8:1:2:ffff:ffff:ffff:ffff")

      assert a == "2001:db8:1:2::/64"
      assert a == b
      refute a == RateLimit.ip_key("2001:db8:1:3::1")
    end

    test "anything else is used as is" do
      assert RateLimit.ip_key("test-1") == "test-1"
    end
  end

  # What `fun` returns, and the SQL this process ran in it.
  defp queries(fun) do
    test = self()
    id = make_ref()

    :telemetry.attach(
      id,
      [:app, :repo, :query],
      fn _event, _time, meta, _config -> if self() == test, do: send(test, {id, meta.query}) end,
      nil
    )

    result = fun.()
    :telemetry.detach(id)
    {result, received(id)}
  end

  defp received(id) do
    receive do
      {^id, query} -> [query | received(id)]
    after
      0 -> []
    end
  end

  defp writes(queries), do: Enum.reject(queries, &String.starts_with?(&1, "SELECT"))
end
