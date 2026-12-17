defmodule App.RateLimit do
  @moduledoc """
  Counts tries per key in fixed windows, in the database, so every server adds to one
  count and a deploy doesn't reset it. A key that names a person holds a hash
  (App.Model.Event.who/1), never their email or phone number: the table is in every backup.
  """

  alias App.Model.RateCount
  alias Service.Clock

  @doc "The key's count in the current window of `scale` milliseconds."
  def get(key, scale), do: RateCount.get(key, window_end(scale))

  @doc """
  Adds one to the key's count and returns it, each number to one caller only. The count
  stops at `last`, the highest one the caller acts on: from there this returns `last + 1`
  and only reads, so a flood doesn't hold SQLite's one writer.
  """
  def inc(key, scale, last) do
    expires_at = window_end(scale)

    if RateCount.get(key, expires_at) < last do
      RateCount.add(key, expires_at, last) || last + 1
    else
      last + 1
    end
  end

  # Windows start at multiples of `scale` since 1970, so servers agree on them.
  defp window_end(scale) do
    now = DateTime.to_unix(Clock.utc_now(), :millisecond)

    ((div(now, scale) + 1) * scale)
    |> DateTime.from_unix!(:millisecond)
    |> DateTime.truncate(:second)
  end

  @doc """
  The part of a client IP that per-IP limits count against. An IPv4 address counts on
  its own. An IPv6 address counts by its /64, since anyone on IPv6 gets a whole /64 and
  could step through it to dodge a per-address cap (#176). Anything else, like a test's
  made-up IP, is used as is.
  """
  def ip_key(ip) when is_binary(ip) do
    case ip |> String.to_charlist() |> :inet.parse_address() do
      {:ok, {a, b, c, d, _e, _f, _g, _h}} -> prefix_64(a, b, c, d)
      _ipv4_or_other -> ip
    end
  end

  defp prefix_64(a, b, c, d) do
    {a, b, c, d, 0, 0, 0, 0} |> :inet.ntoa() |> to_string() |> Kernel.<>("/64")
  end
end
