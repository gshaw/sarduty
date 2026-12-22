defmodule Web.MembershipLetterController do
  use Web, :controller

  alias App.Model.Member
  alias App.Model.PublishedPDF
  alias App.Operation.GetMembershipLetter

  def create(conn, %{"id" => id} = params) do
    %{current_team: team, current_user: user} = conn.assigns
    member = Member.find!(team, id)

    case GetMembershipLetter.call(team, member, :team_admin, user, DateTime.utc_now()) do
      {:ok, letter} ->
        attachment = PublishedPDF.attachment(letter)

        send_download(conn, {:binary, attachment.content},
          filename: attachment.filename,
          content_type: attachment.content_type
        )

      {:error, message} ->
        conn |> put_flash(:error, message) |> redirect(to: tab_path(team, member, params["tab"]))
    end
  end

  defp tab_path(team, member, "qualifications"),
    do: ~p"/teams/#{team}/members/#{member}/qualifications"

  defp tab_path(team, member, "groups"), do: ~p"/teams/#{team}/members/#{member}/groups"
  defp tab_path(team, member, "chores"), do: ~p"/teams/#{team}/members/#{member}/chores"
  defp tab_path(team, member, "equipment"), do: ~p"/teams/#{team}/members/#{member}/equipment"
  defp tab_path(team, member, "standing"), do: ~p"/teams/#{team}/members/#{member}/standing"
  defp tab_path(team, member, "card"), do: ~p"/teams/#{team}/members/#{member}/card"
  defp tab_path(team, member, "fields"), do: ~p"/teams/#{team}/members/#{member}/fields"
  defp tab_path(team, member, "history"), do: ~p"/teams/#{team}/members/#{member}/history"
  defp tab_path(team, member, _attendance), do: ~p"/teams/#{team}/members/#{member}"
end
