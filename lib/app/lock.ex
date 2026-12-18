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
  Holds `key` until the caller's transaction ends, for a short read and write that must
  not run twice at once.
  """
  def hold!(key) when is_binary(key) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [key])
    :ok
  end
end
