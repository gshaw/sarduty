defmodule App.Lock do
  @moduledoc """
  A lock both servers see, for work that waits on D4H or the file store and so can't hold
  a transaction open. It is Postgres's advisory lock, held by the caller's own connection:
  a server that dies lets go of it.
  """

  alias App.Repo

  # As long as the slowest thing done under one: a safety report with 5 files sent to D4H.
  @wait_ms 120_000

  @doc """
  Runs `fun` while nobody else holds `key`, waiting for them first, and returns what it
  returns. Take it before a transaction, never inside one: the wait would hold whatever
  rows the transaction has.
  """
  def run(key, fun) when is_binary(key) do
    # A test's processes share one connection, which an advisory lock can't tell apart.
    if Application.get_env(:sarduty, __MODULE__, [])[:shared_connection],
      do: :global.trans({{__MODULE__, key}, self()}, fun),
      else: Repo.checkout(fn -> locked(key, fun) end, timeout: :infinity)
  end

  defp locked(key, fun) do
    Repo.query!("SELECT pg_advisory_lock(hashtextextended($1, 0))", [key], timeout: @wait_ms)

    try do
      fun.()
    after
      Repo.query("SELECT pg_advisory_unlock(hashtextextended($1, 0))", [key])
    end
  end

  @doc """
  Runs `fun` only if nobody holds `key`, as `{:ok, result}`, or answers `:busy` without
  waiting. `held?/1` asks from elsewhere whether it's running.
  """
  def try_run(key, fun) when is_binary(key) do
    if shared_connection?(),
      do: shared_try_run(key, fun),
      else: Repo.checkout(fn -> try_locked(key, fun) end, timeout: :infinity)
  end

  defp try_locked(key, fun) do
    if try_lock(key) do
      try do
        {:ok, fun.()}
      after
        unlock(key)
      end
    else
      :busy
    end
  end

  defp shared_try_run(key, fun) do
    id = {{__MODULE__, key}, self()}

    if :global.set_lock(id, [node()], 0) do
      try do
        {:ok, fun.()}
      after
        :global.del_lock(id, [node()])
      end
    else
      :busy
    end
  end

  @doc "Whether someone holds `key` now, on either server."
  def held?(key) when is_binary(key) do
    if shared_connection?(), do: shared_held?(key), else: Repo.checkout(fn -> pg_held?(key) end)
  end

  defp pg_held?(key) do
    if try_lock(key), do: not unlock(key), else: true
  end

  defp shared_held?(key) do
    id = {{__MODULE__, key}, self()}
    if :global.set_lock(id, [node()], 0), do: not :global.del_lock(id, [node()]), else: true
  end

  defp try_lock(key),
    do:
      Repo.query!("SELECT pg_try_advisory_lock(hashtextextended($1, 0))", [key]).rows == [[true]]

  defp unlock(key) do
    Repo.query!("SELECT pg_advisory_unlock(hashtextextended($1, 0))", [key])
    true
  end

  defp shared_connection?,
    do: Application.get_env(:sarduty, __MODULE__, [])[:shared_connection] == true

  @doc """
  Holds `key` until the caller's transaction ends, for a short read and write that must
  not run twice at once.
  """
  def hold!(key) when is_binary(key) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [key])
    :ok
  end
end
