defmodule Web.MemberPhotoLive do
  use Web, :live_view_app_layout

  # A team admin's Change photo, /teams/:subdomain/members/:id/photo, on every team
  # (#1028): Web.MemberPhotoFormLive's page, the one Add a photo and the email's link use.
  # Its own module so the route is a team admin's: access is a LiveView's, and that page
  # opens to members for their own photo (Web.RouterTest).
  defdelegate mount(params, session, socket), to: Web.MemberPhotoFormLive
  defdelegate handle_event(event, params, socket), to: Web.MemberPhotoFormLive
  defdelegate handle_async(name, result, socket), to: Web.MemberPhotoFormLive
  defdelegate render(assigns), to: Web.MemberPhotoFormLive

  @doc """
  The page for `member`, coming `from` Photos (`:photos`), the ID Card tab (`:card`), or
  the member's page (nil). Saving and Cancel go back there.
  """
  def path(team, member, from \\ nil)
  def path(team, member, nil), do: ~p"/teams/#{team}/members/#{member.id}/photo"

  def path(team, member, from) when from in [:photos, :card],
    do: ~p"/teams/#{team}/members/#{member.id}/photo?#{[from: from]}"
end
