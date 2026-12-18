defmodule App.LockTest do
  # Each process needs a connection of its own, as two servers have, so no sandbox.
  use ExUnit.Case, async: false

  alias App.Lock
  alias App.Repo
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    config = Application.get_env(:sarduty, Lock)
    Application.put_env(:sarduty, Lock, [])
    on_exit(fn -> Application.put_env(:sarduty, Lock, config) end)
  end

  defp holding(key, test) do
    held = fn ->
      send(test, {:held, self()})
      receive do: (:go -> :done)
    end

    Task.async(fn -> Sandbox.unboxed_run(Repo, fn -> Lock.run(key, held) end) end)
  end

  test "one waits for the other, and another key doesn't" do
    first = holding("lock-test:1", self())
    assert_receive {:held, _pid}
    second = holding("lock-test:1", self())
    other = holding("lock-test:2", self())
    assert_receive {:held, other_pid}
    assert other_pid == other.pid
    refute_receive {:held, _pid}, 100

    send(first.pid, :go)
    assert Task.await(first) == :done
    assert_receive {:held, second_pid}
    assert second_pid == second.pid

    send(second.pid, :go)
    send(other.pid, :go)
    assert Task.await_many([second, other]) == [:done, :done]
  end

  test "lets go when the work raises" do
    Sandbox.unboxed_run(Repo, fn ->
      assert_raise RuntimeError, fn -> Lock.run("lock-test:3", fn -> raise "no" end) end
    end)

    again = holding("lock-test:3", self())
    assert_receive {:held, pid}
    send(pid, :go)
    assert Task.await(again) == :done
  end

  # A send of an equipment batch on each server (RunEquipmentBatch).
  test "try_run/2 refuses while another holds the key, and held?/1 sees it from elsewhere" do
    first = holding_try("lock-test:4", self())
    assert_receive {:held, pid}
    unboxed = &Sandbox.unboxed_run(Repo, &1)

    assert unboxed.(fn -> Lock.held?("lock-test:4") end)
    assert unboxed.(fn -> Lock.try_run("lock-test:4", fn -> flunk("ran twice") end) end) == :busy
    refute unboxed.(fn -> Lock.held?("lock-test:5") end)

    send(pid, :go)
    assert Task.await(first) == {:ok, :done}
    refute unboxed.(fn -> Lock.held?("lock-test:4") end)
  end

  # Two changes to one equipment batch, or two prints of labels, on two servers.
  test "hold!/1 makes a second transaction wait until the first ends" do
    test = self()

    holder = fn ->
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transaction(fn ->
            Lock.hold!("lock-test:6")
            send(test, {:held, self()})
            receive do: (:go -> :done)
          end)
        end)
      end)
    end

    first = holder.()
    assert_receive {:held, first_pid}
    second = holder.()
    refute_receive {:held, _pid}, 100

    send(first_pid, :go)
    assert Task.await(first) == {:ok, :done}
    assert_receive {:held, second_pid}
    send(second_pid, :go)
    assert Task.await(second) == {:ok, :done}
  end

  defp holding_try(key, test) do
    held = fn ->
      send(test, {:held, self()})
      receive do: (:go -> :done)
    end

    Task.async(fn -> Sandbox.unboxed_run(Repo, fn -> Lock.try_run(key, held) end) end)
  end
end
