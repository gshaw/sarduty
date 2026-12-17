defmodule Web.NullCharacter do
  @moduledoc """
  Answers 400 to a URL with a null character, which Postgres refuses in text. Only a
  scanner sends one, and it would be a 500 and an error report.
  """
  @behaviour Plug

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    if String.contains?(conn.request_path <> "?" <> conn.query_string, "%00"),
      do: raise(Plug.BadRequestError),
      else: conn
  end
end
