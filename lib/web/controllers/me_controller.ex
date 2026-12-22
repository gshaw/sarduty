defmodule Web.MeController do
  use Web, :controller

  alias App.Model.MemberCard
  alias App.Model.MemberQualificationAward
  alias App.Model.PublishedPDF
  alias App.Model.TaxCreditLetter
  alias App.Operation.BuildApplePass
  alias App.Operation.BuildGooglePass
  alias App.Operation.GetMembershipLetter
  alias App.Repo

  # A member's own downloads (#156). Web.UserAuth.require_team_member sets `member` from
  # the login, so nothing here takes a member id from the URL. A team admin viewing as the
  # member (#425) gets the tax credit letter, but no Wallet pass, which would be
  # the member's on the team admin's phone, and no membership letter, since asking for one
  # publishes it.

  plug :refuse_viewing_as when action in [:apple_pass, :google_pass, :membership_letter]

  def apple_pass(conn, _params) do
    with %MemberCard{} = card <- current_card(conn),
         {:ok, pkpass} <- BuildApplePass.call(card, DateTime.utc_now()) do
      send_download(conn, {:binary, pkpass},
        filename: "#{card.member.team.subdomain}-id-card.pkpass",
        content_type: "application/vnd.apple.pkpass"
      )
    else
      _ -> send_resp(conn, :not_found, "")
    end
  end

  def google_pass(conn, _params) do
    with %MemberCard{} = card <- current_card(conn),
         {:ok, url} <- BuildGooglePass.call(card, DateTime.utc_now()) do
      redirect(conn, external: url)
    else
      _ -> send_resp(conn, :not_found, "")
    end
  end

  # An award's certificate (#314), looked up through the member.
  def certificate(conn, %{"id" => id}) do
    member = conn.assigns.member
    award = MemberQualificationAward.find_certificate!(member, id)
    Web.CertificateResponse.send_certificate(conn, member.team, award)
  end

  def tax_credit_letter(conn, %{"id" => id}) do
    letter = TaxCreditLetter.find_for_member!(conn.assigns.member, id)
    attachment = PublishedPDF.attachment(letter)

    conn
    |> put_resp_content_type(attachment.content_type)
    |> send_resp(200, attachment.content)
  end

  def membership_letter(conn, _params) do
    %{member: member, current_user: user} = conn.assigns

    case GetMembershipLetter.call(member.team, member, :member, user, DateTime.utc_now()) do
      {:ok, letter} ->
        attachment = PublishedPDF.attachment(letter)

        send_download(conn, {:binary, attachment.content},
          filename: attachment.filename,
          content_type: attachment.content_type
        )

      {:error, message} ->
        conn |> put_flash(:error, message) |> redirect(to: ~p"/teams/#{member.team}/me")
    end
  end

  defp refuse_viewing_as(%{assigns: %{viewing_as: nil}} = conn, _opts), do: conn

  defp refuse_viewing_as(conn, _opts) do
    %{member: member} = conn.assigns

    conn
    |> put_flash(:error, Web.UserAuth.view_as_refusal(member))
    |> redirect(to: ~p"/teams/#{member.team}/me")
    |> halt()
  end

  defp current_card(conn) do
    member = conn.assigns.member

    case MemberCard.find_current(member.team, member) do
      nil -> nil
      card -> Repo.preload(card, member: [team: :organization])
    end
  end
end
