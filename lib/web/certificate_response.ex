defmodule Web.CertificateResponse do
  @moduledoc """
  Sends a certificate: an award's, read from D4H (#314), or one a member sent that waits
  for a team admin (#493). Web.FileResponse sends it.
  """

  import Plug.Conn, only: [send_resp: 3]

  alias App.Model.Certificate
  alias App.Model.CertificateFile
  alias App.Operation.LoadCertificate

  def send_certificate(conn, team, award) do
    case LoadCertificate.call(team, award) do
      # D4H's file for an award doesn't change.
      {:ok, file} -> Web.FileResponse.send(conn, file, "private, max-age=3600")
      :error -> send_resp(conn, :not_found, "")
    end
  end

  @doc "A sent certificate's file, while SAR Duty keeps it; a 404 once it is gone."
  def send_sent(conn, %Certificate{} = certificate) do
    case CertificateFile.bytes(certificate) do
      nil ->
        send_resp(conn, :not_found, "")

      bytes ->
        file = %{
          body: bytes,
          content_type: certificate.content_type,
          filename: certificate.file_name,
          # Only a PDF or a JPEG is kept (Service.MemberFile).
          inline?: true
        }

        # The member can change it while it waits, and it goes once decided.
        Web.FileResponse.send(conn, file, "private, no-store")
    end
  end
end
