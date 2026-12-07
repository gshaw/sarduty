# These are named after the HTTP status each one renders, not with an Error suffix.
# credo:disable-for-this-file Credo.Check.Consistency.ExceptionNames
defmodule Web.Status.NotFound do
  defexception message: "💥 404 Not Found", plug_status: 404
end
