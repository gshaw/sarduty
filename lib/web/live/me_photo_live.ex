defmodule Web.MePhotoLive do
  use Web,
      {:live_view_app_layout,
       access: :member, view_events: ["validate", "clean-up", "camera-failed"]}

  # A member's own Change photo, /teams/:subdomain/me/photo, with Member photos on
  # (#1029): Web.MemberPhotoFormLive's page, the one a team admin's Change photo and the
  # email's link use. Its own module so the route is the member's: access is a
  # LiveView's (Web.RouterTest). A team admin viewing as the member sees the page and
  # saves nothing.
  def mount(_params, _session, socket), do: Web.MemberPhotoFormLive.mount_own(socket)
  defdelegate handle_event(event, params, socket), to: Web.MemberPhotoFormLive
  defdelegate handle_async(name, result, socket), to: Web.MemberPhotoFormLive
  defdelegate render(assigns), to: Web.MemberPhotoFormLive

  @doc "The page where the member logged in changes their own photo."
  def path(team), do: ~p"/teams/#{team}/me/photo"
end
