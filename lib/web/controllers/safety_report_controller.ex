defmodule Web.SafetyReportController do
  use Web, :controller

  alias App.Model.SafetyReport
  alias App.Model.Team
  alias App.Operation.SaveSafetyReport

  # A waiting safety report's photo or PDF (#841), while SAR Duty keeps it: one URL for
  # everyone. A team admin gets any of the team's; anyone else only their own, so a team
  # admin viewing as a member gets the member's.
  def file(conn, %{"id" => id, "file_id" => file_id}) do
    report = find!(conn.assigns, id)

    with %{} = file <- Enum.find(report.files, &(to_string(&1.id) == file_id)),
         {:ok, bytes} <- SaveSafetyReport.bytes(report, file) do
      Web.FileResponse.send(conn, response(bytes, file), "private, no-store")
    else
      _gone -> send_resp(conn, :not_found, "")
    end
  end

  defp find!(%{current_team: team} = assigns, id) do
    if !Team.safety_reports?(team), do: raise(Web.Status.NotFound)

    cond do
      assigns.team_admin? -> SafetyReport.find!(team, id)
      assigns.current_member -> SafetyReport.find_for_member!(assigns.current_member, id)
      true -> raise Web.Status.NotFound
    end
  end

  # Only a PDF or a JPEG is kept (Service.MemberFile), so each opens inline.
  defp response(bytes, file),
    do: %{body: bytes, content_type: file.content_type, filename: file.file_name, inline?: true}
end
