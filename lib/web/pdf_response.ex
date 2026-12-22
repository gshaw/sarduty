defmodule Web.PDFResponse do
  @moduledoc """
  Sends a PDF SAR Duty made. It's inline, so every one opens in the browser instead of
  saving (/styles/downloads). Web.PDFLinkTest fails on a PDF sent any other way.
  """

  def send_pdf(conn, content, filename) do
    Phoenix.Controller.send_download(conn, {:binary, content},
      filename: filename,
      content_type: "application/pdf",
      disposition: :inline
    )
  end
end
