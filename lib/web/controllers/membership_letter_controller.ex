defmodule Web.MembershipLetterController do
  use Web, :controller

  alias App.Model.Member
  alias App.Operation.GetMembershipLetter
  alias Web.Components.MemberTabs

  def create(conn, %{"id" => id} = params) do
    %{current_team: team, current_user: user} = conn.assigns
    member = Member.find!(team, id)

    case GetMembershipLetter.call(team, member, :team_admin, user, DateTime.utc_now()) do
      {:ok, letter} ->
        redirect(conn, to: ~p"/teams/#{team}/pdfs/#{letter.id}")

      {:error, message} ->
        conn
        |> put_flash(:error, message)
        |> redirect(to: MemberTabs.path(team, member, params["tab"]))
    end
  end
end
