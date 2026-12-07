defmodule Web.FileResponse do
  @moduledoc """
  Sends a file a member gave SAR Duty, or D4H holds for them. The sandbox and nosniff
  headers keep a file from running as a page, even one opened inline. Chrome still shows
  a PDF under the sandbox header, in its own tab and in a frame, so long as the frame has
  no `sandbox` attribute.
  """

  import Plug.Conn

  @doc "`file` has `body`, `content_type`, `filename`, and `inline?`."
  def send(conn, file, cache_control) do
    disposition = if file.inline?, do: "inline", else: "attachment"

    conn
    |> put_resp_content_type(file.content_type, nil)
    |> put_resp_header(
      "content-disposition",
      ~s(#{disposition}; filename="#{safe(file.filename)}")
    )
    |> put_resp_header("cache-control", cache_control)
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("content-security-policy", "sandbox")
    |> send_resp(200, file.body)
  end

  # A member's file name goes in a header, so quotes and line breaks go.
  defp safe(name), do: String.replace(name, ~r/["\\\r\n]/, "")
end
