defimpl Plug.Exception, for: DBConnection.EncodeError do
  # An id in a URL too big for Postgres, as a scanner sends, names no record, so it's a
  # 404 like any other. Every other encode error is a bug, and stays a 500.
  def status(%{message: "Postgrex expected an integer in " <> _rest}), do: 404
  def status(_error), do: 500

  def actions(_error), do: []
end
