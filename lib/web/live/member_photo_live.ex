defmodule Web.MemberPhotoLive do
  use Web, :live_view_app_layout

  # A team admin's Change photo, /teams/:subdomain/members/:id/photo, on every team
  # (#1028): Web.MemberPhotoFormLive's page, the one a member's own and the email's link
  # use. Its own module so the route is a team admin's: access is a LiveView's
  # (Web.RouterTest).
  def mount(params, _session, socket),
    do: Web.MemberPhotoFormLive.mount_for_team_admin(params, socket)

  defdelegate handle_event(event, params, socket), to: Web.MemberPhotoFormLive
  defdelegate handle_async(name, result, socket), to: Web.MemberPhotoFormLive
  defdelegate render(assigns), to: Web.MemberPhotoFormLive

  @doc """
  The page for `member`, coming `from` the ID card tab (`:card`) or the member's page
  (nil). Saving and Cancel go back there.
  """
  def path(team, member, from \\ nil)
  def path(team, member, nil), do: ~p"/teams/#{team}/members/#{member.id}/photo"

  def path(team, member, :card),
    do: ~p"/teams/#{team}/members/#{member.id}/photo?#{[from: :card]}"

  @doc """
  The page with the photo `member` added that waits (#1029), from their ID card tab: a
  team admin moves it under the oval, and saving accepts it.
  """
  def waiting_path(team, member),
    do: ~p"/teams/#{team}/members/#{member.id}/photo?#{[from: :card, waiting: 1]}"
end
